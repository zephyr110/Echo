use std::io::Read;
use std::time::Duration;

use echo_protocol::*;
use echo_server::state::{AppState, Config};
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use tempfile::TempDir;
use tokio_tungstenite::tungstenite::Message;

struct TestServer {
    addr: String,
    _dir: TempDir,
    handle: tokio::task::JoinHandle<()>,
}

impl Drop for TestServer {
    fn drop(&mut self) {
        self.handle.abort();
    }
}

async fn start_server() -> TestServer {
    let dir = tempfile::tempdir().unwrap();
    let config = Config {
        bind: "127.0.0.1:0".into(),
        data_dir: dir.path().to_path_buf(),
        token_ttl_days: 30,
    };
    let state = AppState::new(config).unwrap();
    let app = echo_server::build_router(state);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap().to_string();
    let handle = tokio::spawn(async move {
        let _ = axum::serve(
            listener,
            app.into_make_service_with_connect_info::<std::net::SocketAddr>(),
        )
        .await;
    });
    TestServer {
        addr,
        _dir: dir,
        handle,
    }
}

fn ureq_result(result: Result<ureq::Response, ureq::Error>) -> (u16, Value) {
    match result {
        Ok(resp) => {
            let status = resp.status();
            let text = resp.into_string().unwrap_or_default();
            (status, serde_json::from_str(&text).unwrap_or(Value::Null))
        }
        Err(ureq::Error::Status(code, resp)) => {
            let text = resp.into_string().unwrap_or_default();
            (code, serde_json::from_str(&text).unwrap_or(Value::Null))
        }
        Err(e) => panic!("http error: {e}"),
    }
}

async fn post_json(addr: &str, path: &str, token: Option<&str>, body: &Value) -> (u16, Value) {
    let url = format!("http://{addr}{path}");
    let token = token.map(str::to_string);
    let body = body.clone();
    tokio::task::spawn_blocking(move || {
        let mut req = ureq::post(&url).set("Content-Type", "application/json");
        if let Some(t) = &token {
            req = req.set("Authorization", &format!("Bearer {t}"));
        }
        ureq_result(req.send_string(&body.to_string()))
    })
    .await
    .unwrap()
}

async fn get_json(addr: &str, path: &str, token: Option<&str>) -> (u16, Value) {
    let url = format!("http://{addr}{path}");
    let token = token.map(str::to_string);
    tokio::task::spawn_blocking(move || {
        let mut req = ureq::get(&url);
        if let Some(t) = &token {
            req = req.set("Authorization", &format!("Bearer {t}"));
        }
        ureq_result(req.call())
    })
    .await
    .unwrap()
}

async fn post_bytes(addr: &str, path: &str, token: Option<&str>, bytes: Vec<u8>) -> (u16, Value) {
    let url = format!("http://{addr}{path}");
    let token = token.map(str::to_string);
    tokio::task::spawn_blocking(move || {
        let mut req = ureq::post(&url).set("Content-Type", "application/octet-stream");
        if let Some(t) = &token {
            req = req.set("Authorization", &format!("Bearer {t}"));
        }
        ureq_result(req.send_bytes(&bytes))
    })
    .await
    .unwrap()
}

async fn get_bytes(addr: &str, path: &str, token: Option<&str>) -> (u16, Vec<u8>) {
    let url = format!("http://{addr}{path}");
    let token = token.map(str::to_string);
    tokio::task::spawn_blocking(move || {
        let mut req = ureq::get(&url);
        if let Some(t) = &token {
            req = req.set("Authorization", &format!("Bearer {t}"));
        }
        match req.call() {
            Ok(resp) => {
                let status = resp.status();
                let mut buf = Vec::new();
                resp.into_reader().read_to_end(&mut buf).unwrap();
                (status, buf)
            }
            Err(ureq::Error::Status(code, resp)) => {
                let mut buf = Vec::new();
                resp.into_reader().read_to_end(&mut buf).unwrap_or(0);
                (code, buf)
            }
            Err(e) => panic!("http error: {e}"),
        }
    })
    .await
    .unwrap()
}

async fn register(addr: &str, username: &str) -> (String, Value) {
    let (status, body) = post_json(
        addr,
        "/api/auth/register",
        None,
        &json!({"username": username, "password": "secret1"}),
    )
    .await;
    assert_eq!(status, 200, "register failed: {body}");
    (
        body["token"].as_str().unwrap().to_string(),
        body["user"].clone(),
    )
}

type Ws =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

struct WsClient {
    ws: Ws,
    events: Vec<Value>,
    id_counter: u32,
}

impl WsClient {
    async fn connect(addr: &str) -> Self {
        let (ws, _) = tokio_tungstenite::connect_async(format!("ws://{addr}/ws"))
            .await
            .unwrap();
        Self {
            ws,
            events: Vec::new(),
            id_counter: 0,
        }
    }

    async fn send_raw(&mut self, text: &str) {
        self.ws.send(Message::Text(text.into())).await.unwrap();
    }

    async fn recv_json(&mut self) -> Value {
        loop {
            let msg = tokio::time::timeout(Duration::from_secs(5), self.ws.next())
                .await
                .expect("ws frame timeout")
                .expect("ws closed")
                .expect("ws error");
            if let Message::Text(t) = msg {
                return serde_json::from_str(t.as_str()).unwrap();
            }
        }
    }

    async fn request(&mut self, kind: &str, data: Value) -> Value {
        self.id_counter += 1;
        let id = format!("r{}", self.id_counter);
        self.send_raw(&json!({"id": id, "type": kind, "data": data}).to_string())
            .await;
        loop {
            let frame = self.recv_json().await;
            if frame["type"] == "reply" && frame["id"] == id.as_str() {
                return frame;
            }
            if frame["type"] == "event" {
                self.events.push(frame);
            }
        }
    }

    async fn request_ok(&mut self, kind: &str, data: Value) -> Value {
        let r = self.request(kind, data).await;
        assert_eq!(r["ok"], true, "expected ok for {kind}: {r}");
        r["data"].clone()
    }

    async fn request_err(&mut self, kind: &str, data: Value) -> String {
        let r = self.request(kind, data).await;
        assert_eq!(r["ok"], false, "expected error for {kind}: {r}");
        r["error"]["code"].as_str().unwrap_or_default().to_string()
    }

    async fn auth(&mut self, token: &str) -> Value {
        self.request_ok("auth", json!({"token": token})).await
    }

    async fn wait_event(&mut self, name: &str) -> Value {
        if let Some(pos) = self.events.iter().position(|e| e["event"] == name) {
            return self.events.remove(pos);
        }
        let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
        loop {
            let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
            assert!(!remaining.is_zero(), "timed out waiting for event {name}");
            let msg = tokio::time::timeout(remaining, self.ws.next())
                .await
                .unwrap_or_else(|_| panic!("timed out waiting for event {name}"))
                .expect("ws closed")
                .expect("ws error");
            if let Message::Text(t) = msg {
                let frame: Value = serde_json::from_str(t.as_str()).unwrap();
                if frame["type"] == "event" {
                    if frame["event"] == name {
                        return frame;
                    }
                    self.events.push(frame);
                }
            }
        }
    }

    async fn expect_no_event(&mut self, name: &str, wait_ms: u64) {
        assert!(
            self.events.iter().all(|e| e["event"] != name),
            "unexpected buffered event {name}"
        );
        let deadline = tokio::time::Instant::now() + Duration::from_millis(wait_ms);
        loop {
            let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
            if remaining.is_zero() {
                return;
            }
            match tokio::time::timeout(remaining, self.ws.next()).await {
                Err(_) => return,
                Ok(Some(Ok(Message::Text(t)))) => {
                    let frame: Value = serde_json::from_str(t.as_str()).unwrap();
                    if frame["type"] == "event" {
                        assert_ne!(frame["event"], name, "unexpected event: {frame}");
                        self.events.push(frame);
                    }
                }
                Ok(Some(Ok(Message::Close(_)))) | Ok(Some(Err(_))) | Ok(None) => return,
                Ok(Some(Ok(_))) => continue,
            }
        }
    }

    async fn close(mut self) {
        let _ = self.ws.close(None).await;
    }
}

async fn connect_pair(addr: &str) -> (WsClient, WsClient) {
    let (alice_token, _) = register(addr, "alice").await;
    let (bob_token, _) = register(addr, "bob").await;
    let mut alice = WsClient::connect(addr).await;
    let auth1 = alice.auth(&alice_token).await;
    let mut bob = WsClient::connect(addr).await;
    let auth2 = bob.auth(&bob_token).await;
    alice
        .request_ok("contacts.add", json!({"user_id": auth2["user"]["id"]}))
        .await;
    bob.wait_event("contact.added").await;
    let _ = (auth1, auth2);
    (alice, bob)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn health_ok() {
    let srv = start_server().await;
    let (status, body) = get_json(&srv.addr, "/api/health", None).await;
    assert_eq!(status, 200);
    assert_eq!(body["ok"], true);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn register_login_logout_flow() {
    let srv = start_server().await;

    let (status, body) = post_json(
        &srv.addr,
        "/api/auth/register",
        None,
        &json!({"username": "alice", "password": "secret1"}),
    )
    .await;
    assert_eq!(status, 200);
    let token = body["token"].as_str().unwrap().to_string();
    assert_eq!(body["user"]["username"], "alice");
    assert_eq!(body["user"]["display_name"], "alice");

    let (status, body) = post_json(
        &srv.addr,
        "/api/auth/register",
        None,
        &json!({"username": "alice", "password": "secret1"}),
    )
    .await;
    assert_eq!(status, 409);
    assert_eq!(body["code"], "USER_EXISTS");

    let (status, body) = post_json(
        &srv.addr,
        "/api/auth/register",
        None,
        &json!({"username": "ab", "password": "secret1"}),
    )
    .await;
    assert_eq!(status, 400);
    assert_eq!(body["code"], "BAD_REQUEST");

    let (status, body) = post_json(
        &srv.addr,
        "/api/auth/login",
        None,
        &json!({"username": "alice", "password": "wrong-password"}),
    )
    .await;
    assert_eq!(status, 401);
    assert_eq!(body["code"], "AUTH_INVALID");

    let (status, body) = post_json(
        &srv.addr,
        "/api/auth/login",
        None,
        &json!({"username": "alice", "password": "secret1"}),
    )
    .await;
    assert_eq!(status, 200);
    let token2 = body["token"].as_str().unwrap().to_string();
    assert_ne!(token, token2);

    let mut ws = WsClient::connect(&srv.addr).await;
    ws.auth(&token2).await;
    let (status, _) = post_json(&srv.addr, "/api/auth/logout", Some(&token2), &json!({})).await;
    assert_eq!(status, 200);
    let msg = tokio::time::timeout(Duration::from_secs(5), ws.ws.next())
        .await
        .expect("ws should be closed after logout")
        .expect("stream ended")
        .expect("ws error");
    assert!(
        matches!(msg, Message::Close(_)),
        "expected close frame, got {msg:?}"
    );
    let (status, _) = post_json(&srv.addr, "/api/auth/logout", Some(&token2), &json!({})).await;
    assert_eq!(status, 401);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn login_rate_limited_after_failures() {
    let srv = start_server().await;
    register(&srv.addr, "carol").await;
    for _ in 0..5 {
        let (status, _) = post_json(
            &srv.addr,
            "/api/auth/login",
            None,
            &json!({"username": "carol", "password": "nope-nope"}),
        )
        .await;
        assert_eq!(status, 401);
    }
    let (status, body) = post_json(
        &srv.addr,
        "/api/auth/login",
        None,
        &json!({"username": "carol", "password": "secret1"}),
    )
    .await;
    assert_eq!(status, 429, "expected rate limit, got {body}");
    assert_eq!(body["code"], "RATE_LIMITED");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn register_rate_limited_per_ip() {
    let srv = start_server().await;
    for i in 0..10 {
        let (status, body) = post_json(
            &srv.addr,
            "/api/auth/register",
            None,
            &json!({"username": format!("user{i}"), "password": "secret1"}),
        )
        .await;
        assert_eq!(status, 200, "register user{i} failed: {body}");
    }
    let (status, body) = post_json(
        &srv.addr,
        "/api/auth/register",
        None,
        &json!({"username": "user10", "password": "secret1"}),
    )
    .await;
    assert_eq!(status, 429, "expected ip rate limit, got {body}");
    assert_eq!(body["code"], "RATE_LIMITED");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn ws_requires_auth_first_and_rejects_bad_token() {
    let srv = start_server().await;

    let mut ws = WsClient::connect(&srv.addr).await;
    ws.send_raw(&json!({"id": "x1", "type": "contacts.list", "data": {}}).to_string())
        .await;
    let frame = ws.recv_json().await;
    assert_eq!(frame["type"], "reply");
    assert_eq!(frame["ok"], false);
    assert_eq!(frame["error"]["code"], "AUTH_REQUIRED");

    let mut ws = WsClient::connect(&srv.addr).await;
    ws.send_raw(&json!({"id": "x2", "type": "auth", "data": {"token": "bogus"}}).to_string())
        .await;
    let frame = ws.recv_json().await;
    assert_eq!(frame["ok"], false);
    assert_eq!(frame["error"]["code"], "AUTH_INVALID");

    let mut ws = WsClient::connect(&srv.addr).await;
    ws.send_raw("not json at all").await;
    let frame = ws.recv_json().await;
    assert_eq!(frame["ok"], false);
    assert_eq!(frame["error"]["code"], "BAD_REQUEST");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn contacts_presence_and_lists() {
    let srv = start_server().await;
    let (alice_token, alice_user) = register(&srv.addr, "alice").await;
    let (bob_token, bob_user) = register(&srv.addr, "bob").await;

    let mut alice = WsClient::connect(&srv.addr).await;
    let auth = alice.auth(&alice_token).await;
    assert_eq!(auth["user"]["id"], alice_user["id"]);
    assert_eq!(auth["user"]["online"], true);
    assert_eq!(auth["contacts"].as_array().unwrap().len(), 0);

    let mut bob = WsClient::connect(&srv.addr).await;
    bob.auth(&bob_token).await;

    let added = alice
        .request_ok("contacts.add", json!({"user_id": bob_user["id"]}))
        .await;
    assert_eq!(added["contact"]["username"], "bob");
    assert_eq!(added["contact"]["online"], true);

    let ev = bob.wait_event("contact.added").await;
    assert_eq!(ev["data"]["user"]["username"], "alice");

    let list = bob.request_ok("contacts.list", json!({})).await;
    assert_eq!(list["contacts"].as_array().unwrap().len(), 1);
    assert_eq!(list["contacts"][0]["username"], "alice");
    assert_eq!(list["contacts"][0]["online"], true);

    bob.close().await;
    let ev = alice.wait_event("presence").await;
    assert_eq!(ev["data"]["user_id"], bob_user["id"]);
    assert_eq!(ev["data"]["online"], false);

    let removed = alice
        .request_ok("contacts.remove", json!({"user_id": bob_user["id"]}))
        .await;
    assert_eq!(removed["ok"], true);
    let list = alice.request_ok("contacts.list", json!({})).await;
    assert_eq!(list["contacts"].as_array().unwrap().len(), 0);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn keys_publish_and_fetch_consumes_otks() {
    let srv = start_server().await;
    let (alice, mut bob) = connect_pair(&srv.addr).await;
    let mut alice = alice;

    let bob_user = post_json(
        &srv.addr,
        "/api/auth/login",
        None,
        &json!({"username": "bob", "password": "secret1"}),
    )
    .await
    .1["user"]["id"]
        .as_str()
        .unwrap()
        .to_string();

    let published = bob
        .request_ok(
            "keys.publish",
            json!({"identity_key": "bob-ik", "signing_key": "bob-sk", "one_time_keys": ["k1", "k2"]}),
        )
        .await;
    assert_eq!(published["otk_count"], 2);

    let bundle1 = alice
        .request_ok("keys.fetch", json!({"user_id": bob_user}))
        .await;
    assert_eq!(bundle1["identity_key"], "bob-ik");
    assert_eq!(bundle1["signing_key"], "bob-sk");
    assert_eq!(bundle1["one_time_key"], "k1");

    let bundle2 = alice
        .request_ok("keys.fetch", json!({"user_id": bob_user}))
        .await;
    assert_eq!(bundle2["one_time_key"], "k2");

    let code = alice
        .request_err("keys.fetch", json!({"user_id": bob_user}))
        .await;
    assert_eq!(code, "OTK_EXHAUSTED");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn keys_publish_rotation_clears_old_otks() {
    let srv = start_server().await;
    let (alice_token, _) = register(&srv.addr, "alice").await;
    let (bob_token, bob_user) = register(&srv.addr, "bob").await;
    let mut alice = WsClient::connect(&srv.addr).await;
    alice.auth(&alice_token).await;
    let mut bob = WsClient::connect(&srv.addr).await;
    bob.auth(&bob_token).await;
    let bob_id = bob_user["id"].as_str().unwrap();
    alice
        .request_ok("contacts.add", json!({"user_id": bob_id}))
        .await;
    bob.wait_event("contact.added").await;

    bob.request_ok(
        "keys.publish",
        json!({"identity_key": "ik1", "signing_key": "sk1", "one_time_keys": ["k1", "k2"]}),
    )
    .await;
    bob.request_ok(
        "keys.publish",
        json!({"identity_key": "ik1", "signing_key": "sk1", "one_time_keys": ["k3"]}),
    )
    .await;
    let bundle = alice
        .request_ok("keys.fetch", json!({"user_id": bob_id}))
        .await;
    assert_eq!(bundle["one_time_key"], "k1");

    // 同一身份重复发布不清旧 OTK
    let republished = bob
        .request_ok(
            "keys.publish",
            json!({"identity_key": "ik1", "signing_key": "sk1", "one_time_keys": []}),
        )
        .await;
    assert_eq!(republished["otk_count"], 2);

    // 身份密钥轮换：旧 OTK 全部作废，只剩本次发布的
    let rotated = bob
        .request_ok(
            "keys.publish",
            json!({"identity_key": "ik2", "signing_key": "sk2", "one_time_keys": ["k4"]}),
        )
        .await;
    assert_eq!(rotated["otk_count"], 1);
    let bundle = alice
        .request_ok("keys.fetch", json!({"user_id": bob_id}))
        .await;
    assert_eq!(bundle["identity_key"], "ik2");
    assert_eq!(bundle["one_time_key"], "k4");
    let code = alice
        .request_err("keys.fetch", json!({"user_id": bob_id}))
        .await;
    assert_eq!(code, "OTK_EXHAUSTED");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn keys_fetch_blocked_and_rate_limited() {
    let srv = start_server().await;
    let (mut alice, mut bob) = connect_pair(&srv.addr).await;
    let user_id = |name: &'static str| {
        let addr = srv.addr.clone();
        async move {
            post_json(
                &addr,
                "/api/auth/login",
                None,
                &json!({"username": name, "password": "secret1"}),
            )
            .await
            .1["user"]["id"]
                .as_str()
                .unwrap()
                .to_string()
        }
    };
    let alice_id = user_id("alice").await;
    let bob_id = user_id("bob").await;
    let otks: Vec<String> = (0..40).map(|i| format!("k{i}")).collect();
    bob.request_ok(
        "keys.publish",
        json!({"identity_key": "bob-ik", "signing_key": "bob-sk", "one_time_keys": otks}),
    )
    .await;

    bob.request_ok("block.add", json!({"user_id": alice_id}))
        .await;
    let code = alice
        .request_err("keys.fetch", json!({"user_id": bob_id}))
        .await;
    assert_eq!(code, "BLOCKED");
    bob.request_ok("block.remove", json!({"user_id": alice_id}))
        .await;

    // 被拒的那次也占额度：再成功 29 次后即触发限流
    for _ in 0..29 {
        alice
            .request_ok("keys.fetch", json!({"user_id": bob_id}))
            .await;
    }
    let code = alice
        .request_err("keys.fetch", json!({"user_id": bob_id}))
        .await;
    assert_eq!(code, "RATE_LIMITED");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn keys_fetch_requires_contact_and_requires_keys() {
    let srv = start_server().await;
    let (alice_token, _) = register(&srv.addr, "alice").await;
    let (_, carol_user) = register(&srv.addr, "carol").await;
    let mut alice = WsClient::connect(&srv.addr).await;
    alice.auth(&alice_token).await;

    let code = alice
        .request_err("keys.fetch", json!({"user_id": carol_user["id"]}))
        .await;
    assert_eq!(code, "NOT_CONTACT");

    alice
        .request_ok("contacts.add", json!({"user_id": carol_user["id"]}))
        .await;
    let code = alice
        .request_err("keys.fetch", json!({"user_id": carol_user["id"]}))
        .await;
    assert_eq!(code, "KEY_NOT_FOUND");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn message_send_events_idempotency_read_and_sync() {
    let srv = start_server().await;
    let (alice_token, alice_user) = register(&srv.addr, "alice").await;
    let (bob_token, bob_user) = register(&srv.addr, "bob").await;
    let mut alice = WsClient::connect(&srv.addr).await;
    alice.auth(&alice_token).await;
    let mut bob = WsClient::connect(&srv.addr).await;
    bob.auth(&bob_token).await;
    alice
        .request_ok("contacts.add", json!({"user_id": bob_user["id"]}))
        .await;
    bob.wait_event("contact.added").await;

    let sent = alice
        .request_ok(
            "message.send",
            json!({"client_msg_id": "c-1", "to": bob_user["id"], "envelope_kind": "prekey", "envelope": "ENV1"}),
        )
        .await;
    let msg_id = sent["message_id"].as_i64().unwrap();
    assert!(msg_id > 0);

    let ev = bob.wait_event("message.new").await;
    assert_eq!(ev["data"]["message_id"], msg_id);
    assert_eq!(ev["data"]["client_msg_id"], "c-1");
    assert_eq!(ev["data"]["from"], alice_user["id"]);
    assert_eq!(ev["data"]["envelope_kind"], "prekey");
    assert_eq!(ev["data"]["envelope"], "ENV1");

    let dup = alice
        .request_ok(
            "message.send",
            json!({"client_msg_id": "c-1", "to": bob_user["id"], "envelope_kind": "prekey", "envelope": "ENV1"}),
        )
        .await;
    assert_eq!(dup["message_id"], msg_id);
    bob.expect_no_event("message.new", 200).await;

    let sync = bob
        .request_ok("sync", json!({"after_id": 0, "limit": 10}))
        .await;
    let messages = sync["messages"].as_array().unwrap();
    assert_eq!(messages.len(), 1);
    assert_eq!(messages[0]["id"], msg_id);
    assert_eq!(messages[0]["envelope"], "ENV1");
    assert!(messages[0]["read_at"].is_null());
    assert_eq!(sync["has_more"], false);

    let conv = format!(
        "{}:{}",
        std::cmp::min(
            alice_user["id"].as_str().unwrap(),
            bob_user["id"].as_str().unwrap()
        ),
        std::cmp::max(
            alice_user["id"].as_str().unwrap(),
            bob_user["id"].as_str().unwrap()
        )
    );
    let read = bob
        .request_ok(
            "message.read",
            json!({"conversation_id": conv, "up_to_id": msg_id}),
        )
        .await;
    assert_eq!(read["updated"], 1);
    let read_ev = alice.wait_event("message.read").await;
    assert_eq!(read_ev["data"]["up_to_id"], msg_id);
    assert_eq!(read_ev["data"]["by"], bob_user["id"]);

    let sync2 = bob
        .request_ok("sync", json!({"after_id": 0, "limit": 10}))
        .await;
    assert!(sync2["messages"][0]["read_at"].is_i64());

    let sync3 = bob
        .request_ok("sync", json!({"after_id": msg_id, "limit": 10}))
        .await;
    assert_eq!(sync3["messages"].as_array().unwrap().len(), 0);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn ws_message_rate_limited_per_connection() {
    let srv = start_server().await;
    let (alice_token, _) = register(&srv.addr, "alice").await;
    let (_, bob_user) = register(&srv.addr, "bob").await;
    let mut alice = WsClient::connect(&srv.addr).await;
    alice.auth(&alice_token).await;
    alice
        .request_ok("contacts.add", json!({"user_id": bob_user["id"]}))
        .await;
    for i in 0..30 {
        alice
            .request_ok(
                "message.send",
                json!({"client_msg_id": format!("c-{i}"), "to": bob_user["id"], "envelope_kind": "olm", "envelope": "ENV"}),
            )
            .await;
    }
    let code = alice
        .request_err(
            "message.send",
            json!({"client_msg_id": "c-over", "to": bob_user["id"], "envelope_kind": "olm", "envelope": "ENV"}),
        )
        .await;
    assert_eq!(code, "RATE_LIMITED");

    // 限流只约束发起洪泛的那条连接
    let (carol_token, _) = register(&srv.addr, "carol").await;
    let mut carol = WsClient::connect(&srv.addr).await;
    carol.auth(&carol_token).await;
    carol
        .request_ok("contacts.add", json!({"user_id": bob_user["id"]}))
        .await;
    let sent = carol
        .request_ok(
            "message.send",
            json!({"client_msg_id": "c-c1", "to": bob_user["id"], "envelope_kind": "olm", "envelope": "ENV"}),
        )
        .await;
    assert!(sent["message_id"].as_i64().unwrap() > 0);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn message_send_requires_contact_and_rejects_bad_payload() {
    let srv = start_server().await;
    let (alice_token, _) = register(&srv.addr, "alice").await;
    let (_, bob_user) = register(&srv.addr, "bob").await;
    let mut alice = WsClient::connect(&srv.addr).await;
    alice.auth(&alice_token).await;

    let code = alice
        .request_err(
            "message.send",
            json!({"client_msg_id": "c-1", "to": bob_user["id"], "envelope_kind": "olm", "envelope": "E"}),
        )
        .await;
    assert_eq!(code, "NOT_CONTACT");

    alice
        .request_ok("contacts.add", json!({"user_id": bob_user["id"]}))
        .await;

    let code = alice
        .request_err(
            "message.send",
            json!({"client_msg_id": "c-2", "to": bob_user["id"], "envelope_kind": "bogus", "envelope": "E"}),
        )
        .await;
    assert_eq!(code, "BAD_REQUEST");

    let huge = "A".repeat(MAX_ENVELOPE_BYTES + 1);
    let code = alice
        .request_err(
            "message.send",
            json!({"client_msg_id": "c-3", "to": bob_user["id"], "envelope_kind": "olm", "envelope": huge}),
        )
        .await;
    assert_eq!(code, "PAYLOAD_TOO_LARGE");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn typing_and_blocking() {
    let srv = start_server().await;
    let (mut alice, mut bob) = connect_pair(&srv.addr).await;
    let alice_id = post_json(
        &srv.addr,
        "/api/auth/login",
        None,
        &json!({"username": "alice", "password": "secret1"}),
    )
    .await
    .1["user"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let bob_id = post_json(
        &srv.addr,
        "/api/auth/login",
        None,
        &json!({"username": "bob", "password": "secret1"}),
    )
    .await
    .1["user"]["id"]
        .as_str()
        .unwrap()
        .to_string();

    alice
        .request_ok("typing", json!({"to": bob_id, "active": true}))
        .await;
    let ev = bob.wait_event("typing").await;
    assert_eq!(ev["data"]["from"], alice_id);
    assert_eq!(ev["data"]["active"], true);

    bob.request_ok("block.add", json!({"user_id": alice_id}))
        .await;
    let blocks = bob.request_ok("blocks.list", json!({})).await;
    assert_eq!(blocks["user_ids"], json!([alice_id]));
    alice
        .request_ok("typing", json!({"to": bob_id, "active": true}))
        .await;
    bob.expect_no_event("typing", 200).await;

    let code = alice
        .request_err(
            "message.send",
            json!({"client_msg_id": "c-1", "to": bob_id, "envelope_kind": "olm", "envelope": "E"}),
        )
        .await;
    assert_eq!(code, "BLOCKED");

    bob.request_ok("block.remove", json!({"user_id": alice_id}))
        .await;
    alice
        .request_ok(
            "message.send",
            json!({"client_msg_id": "c-2", "to": bob_id, "envelope_kind": "olm", "envelope": "E"}),
        )
        .await;
    bob.wait_event("message.new").await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn profile_update_and_users_search() {
    let srv = start_server().await;
    let (alice_token, _) = register(&srv.addr, "alice").await;
    let (bob_token, _) = register(&srv.addr, "bob").await;
    let mut alice = WsClient::connect(&srv.addr).await;
    alice.auth(&alice_token).await;
    let mut bob = WsClient::connect(&srv.addr).await;
    bob.auth(&bob_token).await;

    let updated = alice
        .request_ok(
            "profile.update",
            json!({"display_name": "Alice Wonder", "signature": "hi"}),
        )
        .await;
    assert_eq!(updated["display_name"], "Alice Wonder");
    assert_eq!(updated["signature"], "hi");
    assert_eq!(updated["online"], true);

    let found = bob
        .request_ok("users.search", json!({"query": "wonder"}))
        .await;
    let users = found["users"].as_array().unwrap();
    assert_eq!(users.len(), 1);
    assert_eq!(users[0]["username"], "alice");
    assert_eq!(users[0]["online"], true);

    let found = bob
        .request_ok("users.search", json!({"query": "bob"}))
        .await;
    assert_eq!(found["users"].as_array().unwrap().len(), 0);

    let empty = bob
        .request_ok("users.search", json!({"query": "   "}))
        .await;
    assert_eq!(empty["users"].as_array().unwrap().len(), 0);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn files_upload_download_requires_auth() {
    let srv = start_server().await;
    let (token, _) = register(&srv.addr, "alice").await;
    let payload = b"ciphertext-bytes-123".to_vec();

    let (status, _) = post_bytes(&srv.addr, "/api/files", None, payload.clone()).await;
    assert_eq!(status, 401);

    let (status, body) = post_bytes(&srv.addr, "/api/files", Some(&token), payload.clone()).await;
    assert_eq!(status, 200);
    let id = body["id"].as_str().unwrap().to_string();
    assert_eq!(body["size"], payload.len() as i64);

    let (status, bytes) = get_bytes(&srv.addr, &format!("/api/files/{id}"), Some(&token)).await;
    assert_eq!(status, 200);
    assert_eq!(bytes, payload);

    let (status, _) = get_bytes(&srv.addr, &format!("/api/files/{id}"), None).await;
    assert_eq!(status, 401);

    let (status, body) =
        get_json(&srv.addr, "/api/files/..%2F..%2Fetc%2Fpasswd", Some(&token)).await;
    assert_eq!(status, 400, "decoded traversal id must be rejected: {body}");
    assert_eq!(body["code"], "BAD_REQUEST");

    let (status, _) = get_json(
        &srv.addr,
        &format!("/api/files/{}", "z".repeat(32)),
        Some(&token),
    )
    .await;
    assert_eq!(status, 400);

    let (status, _) = get_json(
        &srv.addr,
        &format!("/api/files/{}", "0".repeat(32)),
        Some(&token),
    )
    .await;
    assert_eq!(status, 404);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn unknown_command_returns_bad_request() {
    let srv = start_server().await;
    let (token, _) = register(&srv.addr, "alice").await;
    let mut ws = WsClient::connect(&srv.addr).await;
    ws.auth(&token).await;
    ws.send_raw(&json!({"id": "u1", "type": "nope.cmd", "data": {}}).to_string())
        .await;
    let frame = ws.recv_json().await;
    assert_eq!(frame["type"], "reply");
    assert_eq!(frame["id"], "u1");
    assert_eq!(frame["ok"], false);
    assert_eq!(frame["error"]["code"], "BAD_REQUEST");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn reconnecting_replaces_old_connection() {
    let srv = start_server().await;
    let (alice_token, _) = register(&srv.addr, "alice").await;
    let mut ws1 = WsClient::connect(&srv.addr).await;
    ws1.auth(&alice_token).await;
    let mut ws2 = WsClient::connect(&srv.addr).await;
    ws2.auth(&alice_token).await;

    // 旧连接被服务端关闭
    let closed = tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            match ws1.ws.next().await {
                Some(Ok(Message::Close(_))) | Some(Err(_)) | None => break true,
                Some(Ok(_)) => continue,
            }
        }
    })
    .await
    .expect("old connection should be closed by server");
    assert!(closed);

    // 新连接仍是该用户的在线连接：旧连接退出没有把它从在线表里删掉
    let (bob_token, _) = register(&srv.addr, "bob").await;
    let mut bob = WsClient::connect(&srv.addr).await;
    bob.auth(&bob_token).await;
    let alice_id = post_json(
        &srv.addr,
        "/api/auth/login",
        None,
        &json!({"username": "alice", "password": "secret1"}),
    )
    .await
    .1["user"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let added = bob
        .request_ok("contacts.add", json!({"user_id": alice_id}))
        .await;
    assert_eq!(added["contact"]["online"], true);
    let ev = ws2.wait_event("contact.added").await;
    assert_eq!(ev["data"]["user"]["username"], "bob");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn group_create_send_fanout_and_sync() {
    let srv = start_server().await;
    let (alice_token, alice_user) = register(&srv.addr, "alice").await;
    let (bob_token, bob_user) = register(&srv.addr, "bob").await;
    let (carol_token, carol_user) = register(&srv.addr, "carol").await;
    let (dave_token, _) = register(&srv.addr, "dave").await;
    let mut alice = WsClient::connect(&srv.addr).await;
    alice.auth(&alice_token).await;
    let mut bob = WsClient::connect(&srv.addr).await;
    bob.auth(&bob_token).await;
    let mut carol = WsClient::connect(&srv.addr).await;
    carol.auth(&carol_token).await;
    let mut dave = WsClient::connect(&srv.addr).await;
    dave.auth(&dave_token).await;

    // 建群不要求互为联系人
    let created = alice
        .request_ok(
            "group.create",
            json!({"name": "周末小聚", "member_ids": [bob_user["id"], carol_user["id"]]}),
        )
        .await;
    let group = &created["group"];
    let gid = group["id"].as_str().unwrap().to_string();
    assert!(gid.starts_with("g_"));
    assert_eq!(group["name"], "周末小聚");
    assert_eq!(group["owner_id"], alice_user["id"]);
    let members = group["members"].as_array().unwrap();
    assert_eq!(members.len(), 3);
    assert!(members.iter().all(|m| m["online"] == true));

    // 其他成员收到 group.created，发起人自己只拿回复
    let ev = bob.wait_event("group.created").await;
    assert_eq!(ev["data"]["group"]["id"], gid);
    let ev = carol.wait_event("group.created").await;
    assert_eq!(ev["data"]["group"]["id"], gid);
    alice.expect_no_event("group.created", 200).await;

    let list = bob.request_ok("groups.list", json!({})).await;
    assert_eq!(list["groups"].as_array().unwrap().len(), 1);
    assert_eq!(list["groups"][0]["id"], gid);
    let dave_list = dave.request_ok("groups.list", json!({})).await;
    assert!(dave_list["groups"].as_array().unwrap().is_empty());

    // 扇出：每个成员一个信封
    let envelopes = json!([
        {"to": bob_user["id"], "envelope_kind": "prekey", "envelope": "ENV-BOB"},
        {"to": carol_user["id"], "envelope_kind": "olm", "envelope": "ENV-CAROL"}
    ]);
    let sent = alice
        .request_ok(
            "group.send",
            json!({"client_msg_id": "g-1", "group_id": gid, "envelopes": envelopes}),
        )
        .await;
    let msg_id = sent["message_id"].as_i64().unwrap();
    assert!(msg_id > 0);

    let ev = bob.wait_event("message.new").await;
    assert_eq!(ev["data"]["group_id"], gid);
    assert_eq!(ev["data"]["from"], alice_user["id"]);
    assert_eq!(ev["data"]["envelope"], "ENV-BOB");
    assert_eq!(ev["data"]["client_msg_id"], "g-1");
    let ev = carol.wait_event("message.new").await;
    assert_eq!(ev["data"]["group_id"], gid);
    assert_eq!(ev["data"]["envelope"], "ENV-CAROL");
    alice.expect_no_event("message.new", 200).await;
    dave.expect_no_event("message.new", 200).await;

    // 重发同一 client_msg_id 幂等：不重复推送
    let dup = alice
        .request_ok(
            "group.send",
            json!({"client_msg_id": "g-1", "group_id": gid, "envelopes": envelopes}),
        )
        .await;
    assert_eq!(dup["message_id"], msg_id);
    bob.expect_no_event("message.new", 200).await;
    carol.expect_no_event("message.new", 200).await;

    // sync 带回 group_id，to 是收件人自己
    let sync = bob
        .request_ok("sync", json!({"after_id": 0, "limit": 10}))
        .await;
    let messages = sync["messages"].as_array().unwrap();
    assert_eq!(messages.len(), 1);
    assert_eq!(messages[0]["id"], msg_id);
    assert_eq!(messages[0]["group_id"], gid);
    assert_eq!(messages[0]["from"], alice_user["id"]);
    assert_eq!(messages[0]["to"], bob_user["id"]);
    assert_eq!(messages[0]["envelope"], "ENV-BOB");

    // 普通成员也能改名；发起人没收到的只有自己触发的更新
    let renamed = bob
        .request_ok(
            "group.update",
            json!({"group_id": gid, "name": "周末小聚2"}),
        )
        .await;
    assert_eq!(renamed["group"]["name"], "周末小聚2");
    let ev = alice.wait_event("group.updated").await;
    assert_eq!(ev["data"]["group"]["name"], "周末小聚2");
    carol.wait_event("group.updated").await;
    bob.expect_no_event("group.updated", 200).await;

    // 非成员不能发消息、改名；退群幂等成功
    let code = dave
        .request_err(
            "group.send",
            json!({"client_msg_id": "g-x", "group_id": gid, "envelopes": [{"to": bob_user["id"], "envelope_kind": "olm", "envelope": "X"}]}),
        )
        .await;
    assert_eq!(code, "NOT_MEMBER");
    let code = dave
        .request_err("group.update", json!({"group_id": gid, "name": "nope"}))
        .await;
    assert_eq!(code, "NOT_MEMBER");
    let left = dave
        .request_ok("group.leave", json!({"group_id": gid}))
        .await;
    assert_eq!(left["ok"], true);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn group_membership_lifecycle() {
    let srv = start_server().await;
    let (alice_token, alice_user) = register(&srv.addr, "alice").await;
    let (bob_token, bob_user) = register(&srv.addr, "bob").await;
    let (carol_token, carol_user) = register(&srv.addr, "carol").await;
    let mut alice = WsClient::connect(&srv.addr).await;
    alice.auth(&alice_token).await;
    let mut bob = WsClient::connect(&srv.addr).await;
    bob.auth(&bob_token).await;
    let mut carol = WsClient::connect(&srv.addr).await;
    carol.auth(&carol_token).await;

    // 只有自己不能建群
    let code = alice
        .request_err(
            "group.create",
            json!({"name": "x", "member_ids": [alice_user["id"]]}),
        )
        .await;
    assert_eq!(code, "BAD_REQUEST");
    let code = alice
        .request_err(
            "group.create",
            json!({"name": "x", "member_ids": ["no-such-user"]}),
        )
        .await;
    assert_eq!(code, "USER_NOT_FOUND");

    let created = alice
        .request_ok(
            "group.create",
            json!({"name": "临时群", "member_ids": [bob_user["id"]]}),
        )
        .await;
    let gid = created["group"]["id"].as_str().unwrap().to_string();
    assert_eq!(created["group"]["members"].as_array().unwrap().len(), 2);
    bob.wait_event("group.created").await;

    // 加人：新成员和原有成员都收到 group.updated
    let added = alice
        .request_ok(
            "group.add_members",
            json!({"group_id": gid, "user_ids": [carol_user["id"]]}),
        )
        .await;
    assert_eq!(added["group"]["members"].as_array().unwrap().len(), 3);
    let ev = bob.wait_event("group.updated").await;
    assert_eq!(ev["data"]["group"]["members"].as_array().unwrap().len(), 3);
    let ev = carol.wait_event("group.updated").await;
    assert_eq!(ev["data"]["group"]["id"], gid);
    alice.expect_no_event("group.updated", 200).await;

    // 重复加同一人：幂等，不推事件
    let again = alice
        .request_ok(
            "group.add_members",
            json!({"group_id": gid, "user_ids": [carol_user["id"]]}),
        )
        .await;
    assert_eq!(again["group"]["members"].as_array().unwrap().len(), 3);
    bob.expect_no_event("group.updated", 200).await;

    // 非群主不能移除成员
    let code = bob
        .request_err(
            "group.remove_members",
            json!({"group_id": gid, "user_ids": [carol_user["id"]]}),
        )
        .await;
    assert_eq!(code, "FORBIDDEN");

    // 群主移除成员：被移除者收到 group.removed，其余成员收到 group.updated
    let removed = alice
        .request_ok(
            "group.remove_members",
            json!({"group_id": gid, "user_ids": [carol_user["id"]]}),
        )
        .await;
    assert_eq!(removed["group"]["members"].as_array().unwrap().len(), 2);
    let ev = carol.wait_event("group.removed").await;
    assert_eq!(ev["data"]["group_id"], gid);
    let ev = bob.wait_event("group.updated").await;
    assert_eq!(ev["data"]["group"]["members"].as_array().unwrap().len(), 2);

    // 被移除后不能发群消息，群列表里也没有了
    let code = carol
        .request_err(
            "group.send",
            json!({"client_msg_id": "c-1", "group_id": gid, "envelopes": [{"to": bob_user["id"], "envelope_kind": "olm", "envelope": "X"}]}),
        )
        .await;
    assert_eq!(code, "NOT_MEMBER");
    let list = carol.request_ok("groups.list", json!({})).await;
    assert!(list["groups"].as_array().unwrap().is_empty());

    // 群主不能移除自己（要用 group.leave）
    let code = alice
        .request_err(
            "group.remove_members",
            json!({"group_id": gid, "user_ids": [alice_user["id"]]}),
        )
        .await;
    assert_eq!(code, "BAD_REQUEST");

    // 群主退群：群主转移给剩下的成员，自己收到 group.removed
    alice
        .request_ok("group.leave", json!({"group_id": gid}))
        .await;
    let ev = bob.wait_event("group.updated").await;
    assert_eq!(ev["data"]["group"]["owner_id"], bob_user["id"]);
    let ev = alice.wait_event("group.removed").await;
    assert_eq!(ev["data"]["group_id"], gid);
    let code = alice
        .request_err(
            "group.send",
            json!({"client_msg_id": "c-2", "group_id": gid, "envelopes": [{"to": bob_user["id"], "envelope_kind": "olm", "envelope": "X"}]}),
        )
        .await;
    assert_eq!(code, "NOT_MEMBER");

    // 最后一人退群：群被删除
    bob.request_ok("group.leave", json!({"group_id": gid}))
        .await;
    let ev = bob.wait_event("group.removed").await;
    assert_eq!(ev["data"]["group_id"], gid);
    let list = bob.request_ok("groups.list", json!({})).await;
    assert!(list["groups"].as_array().unwrap().is_empty());
    let ok = bob
        .request_ok("group.leave", json!({"group_id": gid}))
        .await;
    assert_eq!(ok["ok"], true);
    let code = bob
        .request_err(
            "group.send",
            json!({"client_msg_id": "c-3", "group_id": gid, "envelopes": [{"to": bob_user["id"], "envelope_kind": "olm", "envelope": "X"}]}),
        )
        .await;
    assert_eq!(code, "GROUP_NOT_FOUND");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn group_members_can_fetch_keys_and_blocked_members_are_skipped() {
    let srv = start_server().await;
    let (alice_token, alice_user) = register(&srv.addr, "alice").await;
    let (bob_token, bob_user) = register(&srv.addr, "bob").await;
    let (carol_token, carol_user) = register(&srv.addr, "carol").await;
    let mut alice = WsClient::connect(&srv.addr).await;
    alice.auth(&alice_token).await;
    let mut bob = WsClient::connect(&srv.addr).await;
    bob.auth(&bob_token).await;
    let mut carol = WsClient::connect(&srv.addr).await;
    carol.auth(&carol_token).await;

    bob.request_ok(
        "keys.publish",
        json!({"identity_key": "bob-ik", "signing_key": "bob-sk", "one_time_keys": ["b1", "b2"]}),
    )
    .await;
    carol
        .request_ok(
            "keys.publish",
            json!({"identity_key": "carol-ik", "signing_key": "carol-sk", "one_time_keys": ["c1", "c2"]}),
        )
        .await;

    // 无联系、无共同群：不能取
    let code = bob
        .request_err("keys.fetch", json!({"user_id": carol_user["id"]}))
        .await;
    assert_eq!(code, "NOT_CONTACT");

    let created = alice
        .request_ok(
            "group.create",
            json!({"name": "三人行", "member_ids": [bob_user["id"], carol_user["id"]]}),
        )
        .await;
    let gid = created["group"]["id"].as_str().unwrap().to_string();
    bob.wait_event("group.created").await;
    carol.wait_event("group.created").await;

    // 同群成员（非联系人）之间可以取密钥
    let bundle = bob
        .request_ok("keys.fetch", json!({"user_id": carol_user["id"]}))
        .await;
    assert_eq!(bundle["identity_key"], "carol-ik");
    assert_eq!(bundle["one_time_key"], "c1");

    // 屏蔽后：取密钥被拒，群发时该成员被静默跳过
    alice
        .request_ok("block.add", json!({"user_id": bob_user["id"]}))
        .await;
    let code = alice
        .request_err("keys.fetch", json!({"user_id": bob_user["id"]}))
        .await;
    assert_eq!(code, "BLOCKED");

    let sent = alice
        .request_ok(
            "group.send",
            json!({
                "client_msg_id": "g-b1",
                "group_id": gid,
                "envelopes": [
                    {"to": bob_user["id"], "envelope_kind": "olm", "envelope": "TO-BOB"},
                    {"to": carol_user["id"], "envelope_kind": "olm", "envelope": "TO-CAROL"}
                ]
            }),
        )
        .await;
    assert!(sent["message_id"].as_i64().unwrap() > 0);
    let ev = carol.wait_event("message.new").await;
    assert_eq!(ev["data"]["envelope"], "TO-CAROL");
    bob.expect_no_event("message.new", 300).await;
    let sync = bob
        .request_ok("sync", json!({"after_id": 0, "limit": 10}))
        .await;
    assert!(sync["messages"].as_array().unwrap().is_empty());

    // 解屏蔽后验证：任一信封非法 → 整条请求拒绝，合法信封也不能投递一半
    alice
        .request_ok("block.remove", json!({"user_id": bob_user["id"]}))
        .await;
    let code = alice
        .request_err(
            "group.send",
            json!({
                "client_msg_id": "g-bad",
                "group_id": gid,
                "envelopes": [
                    {"to": carol_user["id"], "envelope_kind": "olm", "envelope": "OK"},
                    {"to": "user-outsider", "envelope_kind": "olm", "envelope": "BAD"}
                ]
            }),
        )
        .await;
    assert_eq!(code, "BAD_REQUEST");
    carol.expect_no_event("message.new", 300).await;

    // 信封发给发起人自己也被拒
    let code = alice
        .request_err(
            "group.send",
            json!({
                "client_msg_id": "g-self",
                "group_id": gid,
                "envelopes": [{"to": alice_user["id"], "envelope_kind": "olm", "envelope": "SELF"}]
            }),
        )
        .await;
    assert_eq!(code, "BAD_REQUEST");
}
