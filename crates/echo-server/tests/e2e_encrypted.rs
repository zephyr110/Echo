use std::path::{Path, PathBuf};
use std::time::Duration;

use echo_server::state::{AppState, Config};
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use tempfile::TempDir;
use tokio_tungstenite::tungstenite::Message;

struct TestServer {
    addr: String,
    dir: TempDir,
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
    TestServer { addr, dir, handle }
}

async fn register(addr: &str, username: &str) -> (String, Value) {
    let url = format!("http://{addr}/api/auth/register");
    let body = json!({"username": username, "password": "secret1"}).to_string();
    let (status, body): (u16, Value) = tokio::task::spawn_blocking(move || {
        match ureq::post(&url)
            .set("Content-Type", "application/json")
            .send_string(&body)
        {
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
    })
    .await
    .unwrap();
    assert_eq!(status, 200, "register failed: {body}");
    (
        body["token"].as_str().unwrap().to_string(),
        body["user"].clone(),
    )
}

fn crypto(req: Value) -> Value {
    let out = echo_crypto::dispatch(&req.to_string());
    let v: Value = serde_json::from_str(&out).unwrap();
    assert_eq!(v["ok"], true, "crypto call failed: {v}");
    v
}

type Ws =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

struct WsClient {
    ws: Ws,
    events: Vec<Value>,
    next_id: u32,
}

impl WsClient {
    async fn connect_auth(addr: &str, token: &str) -> Self {
        let (ws, _) = tokio_tungstenite::connect_async(format!("ws://{addr}/ws"))
            .await
            .unwrap();
        let mut client = Self {
            ws,
            events: Vec::new(),
            next_id: 0,
        };
        let reply = client.request("auth", json!({"token": token})).await;
        assert_eq!(reply["ok"], true, "ws auth failed: {reply}");
        client
    }

    async fn send(&mut self, frame: Value) {
        self.ws
            .send(Message::Text(frame.to_string().into()))
            .await
            .unwrap();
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
        let id = self.next_id.to_string();
        self.next_id += 1;
        self.send(json!({"id": id, "type": kind, "data": data}))
            .await;
        loop {
            let v = self.recv_json().await;
            if v["type"] == "reply" && v["id"] == id.as_str() {
                return v;
            }
            if v["type"] == "event" {
                self.events.push(v);
            }
        }
    }

    async fn wait_event(&mut self, name: &str) -> Value {
        if let Some(pos) = self.events.iter().position(|e| e["event"] == name) {
            return self.events.remove(pos);
        }
        loop {
            let v = self.recv_json().await;
            if v["type"] == "event" && v["event"] == name {
                return v;
            }
            if v["type"] == "event" {
                self.events.push(v);
            }
        }
    }
}

fn collect_files(dir: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let mut stack = vec![dir.to_path_buf()];
    while let Some(d) = stack.pop() {
        if let Ok(rd) = std::fs::read_dir(&d) {
            for e in rd.flatten() {
                let p = e.path();
                if p.is_dir() {
                    stack.push(p);
                } else {
                    out.push(p);
                }
            }
        }
    }
    out
}

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.windows(needle.len()).any(|w| w == needle)
}

#[tokio::test]
async fn encrypted_conversation_keeps_server_blind() {
    let server = start_server().await;
    let addr = server.addr.clone();
    let (a_tok, a_user) = register(&addr, "alice").await;
    let (b_tok, b_user) = register(&addr, "bob").await;
    let a_id = a_user["id"].as_str().unwrap().to_string();
    let b_id = b_user["id"].as_str().unwrap().to_string();

    let mut alice_ws = WsClient::connect_auth(&addr, &a_tok).await;
    let mut bob_ws = WsClient::connect_auth(&addr, &b_tok).await;

    let r = alice_ws
        .request("contacts.add", json!({"user_id": b_id}))
        .await;
    assert_eq!(r["ok"], true, "{r}");
    let ev = bob_ws.wait_event("contact.added").await;
    assert_eq!(ev["data"]["user"]["id"], a_id.as_str());

    let alice_acct = crypto(json!({"op": "generate_account"}));
    let bob_acct = crypto(json!({"op": "generate_account"}));
    let alice_otks = crypto(json!({
        "op": "generate_one_time_keys",
        "pickle": alice_acct["pickle"],
        "count": 5,
    }));
    let bob_otks = crypto(json!({
        "op": "generate_one_time_keys",
        "pickle": bob_acct["pickle"],
        "count": 5,
    }));
    let alice_pickle = alice_otks["pickle"].clone();
    let bob_pickle = bob_otks["pickle"].clone();

    let r = alice_ws
        .request(
            "keys.publish",
            json!({
                "identity_key": alice_acct["identity_key"],
                "signing_key": alice_acct["signing_key"],
                "one_time_keys": alice_otks["one_time_keys"],
            }),
        )
        .await;
    assert_eq!(r["ok"], true, "{r}");
    let r = bob_ws
        .request(
            "keys.publish",
            json!({
                "identity_key": bob_acct["identity_key"],
                "signing_key": bob_acct["signing_key"],
                "one_time_keys": bob_otks["one_time_keys"],
            }),
        )
        .await;
    assert_eq!(r["ok"], true, "{r}");

    let bundle = alice_ws
        .request("keys.fetch", json!({"user_id": b_id}))
        .await;
    assert_eq!(bundle["ok"], true, "{bundle}");
    let bundle = bundle["data"].clone();
    assert_eq!(bundle["identity_key"], bob_acct["identity_key"]);

    let alice_bundle = bob_ws.request("keys.fetch", json!({"user_id": a_id})).await;
    assert_eq!(alice_bundle["ok"], true, "{alice_bundle}");
    let alice_identity = alice_bundle["data"]["identity_key"]
        .as_str()
        .unwrap()
        .to_string();

    let payload_text = "E2E-SECRET-MARKER-9f3a 绝密消息";
    let payload = json!({"kind": "text", "text": payload_text}).to_string();
    let out = crypto(json!({
        "op": "create_outbound",
        "pickle": alice_pickle,
        "identity_key": bundle["identity_key"],
        "one_time_key": bundle["one_time_key"],
    }));
    let alice_session = out["session_pickle"].clone();
    let enc = crypto(json!({
        "op": "encrypt",
        "session_pickle": alice_session,
        "plaintext": payload,
    }));
    let alice_session = enc["session_pickle"].clone();

    let sent = alice_ws
        .request(
            "message.send",
            json!({
                "client_msg_id": "m1",
                "to": b_id,
                "envelope_kind": "prekey",
                "envelope": enc["envelope"],
            }),
        )
        .await;
    assert_eq!(sent["ok"], true, "{sent}");

    let ev = bob_ws.wait_event("message.new").await;
    assert_eq!(ev["data"]["from"], a_id.as_str());
    assert_eq!(ev["data"]["envelope_kind"], "prekey");
    let env_in = ev["data"]["envelope"].as_str().unwrap();
    assert!(!env_in.contains("SECRET"));

    let inb = crypto(json!({
        "op": "create_inbound",
        "pickle": bob_pickle,
        "identity_key": alice_identity,
        "envelope": env_in,
    }));
    assert_eq!(inb["plaintext"], payload.as_str());
    crypto(json!({"op": "account_info", "pickle": inb["pickle"]}));
    let bob_session = inb["session_pickle"].clone();

    let reply_payload = json!({"kind": "text", "text": "收到，绝密回复 4c1d"}).to_string();
    let enc = crypto(json!({
        "op": "encrypt",
        "session_pickle": bob_session,
        "plaintext": reply_payload,
    }));
    let reply_env: Value = serde_json::from_str(enc["envelope"].as_str().unwrap()).unwrap();
    assert_eq!(reply_env["type"], 1);
    let sent = bob_ws
        .request(
            "message.send",
            json!({
                "client_msg_id": "m2",
                "to": a_id,
                "envelope_kind": "olm",
                "envelope": enc["envelope"],
            }),
        )
        .await;
    assert_eq!(sent["ok"], true, "{sent}");

    let ev = alice_ws.wait_event("message.new").await;
    let dec = crypto(json!({
        "op": "decrypt",
        "session_pickle": alice_session,
        "envelope": ev["data"]["envelope"],
    }));
    assert_eq!(dec["plaintext"], reply_payload.as_str());

    // sync 只返回收到的消息，且都是密文信封
    let sync = alice_ws.request("sync", json!({})).await;
    assert_eq!(sync["ok"], true, "{sync}");
    let msgs = sync["data"]["messages"].as_array().unwrap();
    assert_eq!(msgs.len(), 1);
    assert_eq!(msgs[0]["from"], b_id.as_str());
    assert!(msgs[0]["envelope"]
        .as_str()
        .unwrap()
        .starts_with("{\"type\":"));
    let sync = bob_ws.request("sync", json!({})).await;
    let msgs = sync["data"]["messages"].as_array().unwrap();
    assert_eq!(msgs.len(), 1);
    assert_eq!(msgs[0]["from"], a_id.as_str());

    let markers: [&[u8]; 3] = [
        b"E2E-SECRET-MARKER-9f3a",
        "绝密回复 4c1d".as_bytes(),
        "绝密消息".as_bytes(),
    ];
    let files = collect_files(server.dir.path());
    assert!(!files.is_empty(), "expected server data files");
    for f in &files {
        let bytes = std::fs::read(f).unwrap();
        for m in markers {
            assert!(
                !contains(&bytes, m),
                "plaintext leaked into {}",
                f.display()
            );
        }
    }
}
