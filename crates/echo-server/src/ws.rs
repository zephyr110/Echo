use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::{Duration, Instant};

use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::State;
use axum::response::Response;
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use tokio::sync::{mpsc, watch};

use echo_protocol::*;

use crate::state::{AppState, Conn};
use crate::{auth, db};

const AUTH_TIMEOUT: Duration = Duration::from_secs(15);
// 比 MAX_FRAME_BYTES 留出额外余量；超限由 WebSocket 层直接断开
const WS_MAX_MESSAGE: usize = 2 * 1024 * 1024;
// 单连接 message.send 速率上限：10 秒窗口内最多 30 条
const MESSAGE_RATE_WINDOW: Duration = Duration::from_secs(10);
const MESSAGE_RATE_MAX: u32 = 30;
// 出站帧队列上限：慢客户端不读时在读循环上反压，不无限堆积内存
const OUTBOUND_QUEUE: usize = 64;
// keys.fetch 每分钟每用户上限，防止一次性密钥被快速耗尽
const KEY_FETCH_WINDOW: Duration = Duration::from_secs(60);
const KEY_FETCH_MAX: usize = 30;

struct MessageRate {
    window_start: Instant,
    count: u32,
}

impl MessageRate {
    fn new() -> Self {
        Self {
            window_start: Instant::now(),
            count: 0,
        }
    }

    fn allow(&mut self) -> bool {
        if self.window_start.elapsed() >= MESSAGE_RATE_WINDOW {
            self.window_start = Instant::now();
            self.count = 0;
        }
        if self.count >= MESSAGE_RATE_MAX {
            return false;
        }
        self.count += 1;
        true
    }
}

pub async fn ws_handler(ws: WebSocketUpgrade, State(state): State<Arc<AppState>>) -> Response {
    ws.max_message_size(WS_MAX_MESSAGE)
        .on_upgrade(move |socket| handle_socket(socket, state))
}

fn salvage_id(text: &str) -> String {
    serde_json::from_str::<Value>(text)
        .ok()
        .and_then(|v| v.get("id").and_then(|i| i.as_str()).map(str::to_string))
        .unwrap_or_default()
}

async fn close_with_error(
    tx: mpsc::Sender<String>,
    writer: tokio::task::JoinHandle<()>,
    text: String,
) {
    let _ = tx.send(text).await;
    drop(tx);
    let _ = writer.await;
}

async fn handle_socket(socket: WebSocket, state: Arc<AppState>) {
    let (mut sink, mut stream) = socket.split();
    let (tx, mut rx) = mpsc::channel::<String>(OUTBOUND_QUEUE);
    let writer = tokio::spawn(async move {
        while let Some(text) = rx.recv().await {
            if sink.send(Message::Text(text.into())).await.is_err() {
                break;
            }
        }
        let _ = sink.close().await;
    });

    let first = tokio::time::timeout(AUTH_TIMEOUT, stream.next()).await;
    let first_text = match first {
        Ok(Some(Ok(Message::Text(t)))) => t.to_string(),
        _ => {
            close_with_error(
                tx,
                writer,
                reply_err("", "AUTH_REQUIRED", "authentication required"),
            )
            .await;
            return;
        }
    };
    let frame = match parse_client_frame(&first_text) {
        Ok(f) => f,
        Err(e) => {
            let id = salvage_id(&first_text);
            close_with_error(tx, writer, reply_err(&id, "BAD_REQUEST", &e)).await;
            return;
        }
    };
    if frame.kind != "auth" {
        close_with_error(
            tx,
            writer,
            reply_err(&frame.id, "AUTH_REQUIRED", "first frame must be auth"),
        )
        .await;
        return;
    }
    let auth_data: AuthData = match serde_json::from_value(frame.data.clone()) {
        Ok(d) => d,
        Err(e) => {
            close_with_error(
                tx,
                writer,
                reply_err(&frame.id, "BAD_REQUEST", &format!("bad auth data: {e}")),
            )
            .await;
            return;
        }
    };
    let token_hash = auth::token_hash(&auth_data.token);
    let session = {
        let conn = state.db.lock().unwrap();
        match db::token_session(&conn, &token_hash, auth::now_ms())
            .ok()
            .flatten()
        {
            Some((uid, expires_at)) => {
                let user = db::find_user_by_id(&conn, &uid).ok().flatten();
                let contacts = db::contacts_of(&conn, &uid).unwrap_or_default();
                user.map(|u| (uid, expires_at, u, contacts))
            }
            None => None,
        }
    };
    let Some((uid, expires_at, user_row, mut contacts)) = session else {
        close_with_error(
            tx,
            writer,
            reply_err(&frame.id, "AUTH_INVALID", "invalid or expired token"),
        )
        .await;
        return;
    };

    let mut user = user_row.to_public();
    user.online = true;
    for c in &mut contacts {
        c.online = state.is_online(&c.id);
    }
    // 先入队 auth 回复再登记在线，事件不会抢在认证回复之前到达该连接
    let auth_reply = reply_ok(
        &frame.id,
        serde_json::to_value(AuthOkData {
            user: user.clone(),
            contacts: contacts.clone(),
        })
        .unwrap(),
    );
    if tx.send(auth_reply).await.is_err() {
        drop(tx);
        let _ = writer.await;
        return;
    }

    let conn_id = state.next_conn_id.fetch_add(1, Ordering::Relaxed);
    let (close_tx, mut close_rx) = watch::channel(false);
    // 新连接顶掉旧连接：旧连接收到关闭信号并退出
    let was_online = state.register_conn(
        uid.clone(),
        Conn {
            conn_id,
            tx: tx.clone(),
            token_hash: token_hash.clone(),
            expires_at,
            close: close_tx,
        },
    );

    if !was_online {
        for c in &contacts {
            if c.online {
                let ev = PresenceEvent {
                    user_id: uid.clone(),
                    online: true,
                };
                state.send_to_user(&c.id, event("presence", serde_json::to_value(ev).unwrap()));
            }
        }
    }

    let mut message_rate = MessageRate::new();
    loop {
        let next = tokio::select! {
            _ = close_rx.changed() => break,
            next = stream.next() => next,
        };
        let text = match next {
            Some(Ok(Message::Text(t))) => t.to_string(),
            Some(Ok(Message::Close(_))) | Some(Err(_)) | None => break,
            Some(Ok(_)) => continue,
        };
        if auth::now_ms() >= expires_at {
            let id = salvage_id(&text);
            let _ = tx
                .send(reply_err(&id, "AUTH_INVALID", "token expired"))
                .await;
            break;
        }
        let frame = match parse_client_frame(&text) {
            Ok(f) => f,
            Err(e) => {
                let id = salvage_id(&text);
                let out = reply_err(&id, "BAD_REQUEST", &e);
                let sent = tokio::select! {
                    _ = close_rx.changed() => false,
                    r = tx.send(out) => r.is_ok(),
                };
                if !sent {
                    break;
                }
                continue;
            }
        };
        let out = if frame.kind == "message.send" && !message_rate.allow() {
            reply_err(&frame.id, "RATE_LIMITED", "too many messages, slow down")
        } else {
            match handle_command(&state, &uid, &frame) {
                Ok(data) => reply_ok(&frame.id, data),
                Err(e) => reply_err(&frame.id, e.code, &e.message),
            }
        };
        let sent = tokio::select! {
            _ = close_rx.changed() => false,
            r = tx.send(out) => r.is_ok(),
        };
        if !sent {
            break;
        }
    }

    // 被新连接顶掉的旧连接退出时，不能把新连接从在线表里删掉
    let removed = {
        let mut online = state.online.lock().unwrap();
        if online.get(&uid).map(|c| c.conn_id) == Some(conn_id) {
            online.remove(&uid);
            true
        } else {
            false
        }
    };
    if removed {
        let contacts = {
            let conn = state.db.lock().unwrap();
            db::contacts_of(&conn, &uid).unwrap_or_default()
        };
        for c in contacts {
            let ev = PresenceEvent {
                user_id: uid.clone(),
                online: false,
            };
            state.send_to_user(&c.id, event("presence", serde_json::to_value(ev).unwrap()));
        }
    }
    drop(tx);
    let _ = writer.await;
}

struct CmdErr {
    code: &'static str,
    message: String,
}

impl CmdErr {
    fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }
    fn bad(message: impl Into<String>) -> Self {
        Self::new("BAD_REQUEST", message)
    }
}

fn internal_err(e: impl std::fmt::Display) -> CmdErr {
    CmdErr::new("INTERNAL", e.to_string())
}

fn parse<T: serde::de::DeserializeOwned>(frame: &ClientFrame) -> Result<T, CmdErr> {
    serde_json::from_value(frame.data.clone()).map_err(|e| CmdErr::bad(format!("bad data: {e}")))
}

fn handle_command(state: &Arc<AppState>, uid: &str, frame: &ClientFrame) -> Result<Value, CmdErr> {
    match frame.kind.as_str() {
        "auth" => Err(CmdErr::bad("already authenticated")),

        "keys.publish" => {
            let d: KeyPublishData = parse(frame)?;
            if d.identity_key.is_empty()
                || d.signing_key.is_empty()
                || d.identity_key.len() > 256
                || d.signing_key.len() > 256
            {
                return Err(CmdErr::bad("invalid key material"));
            }
            let keys: Vec<String> = d
                .one_time_keys
                .into_iter()
                .filter(|k| !k.is_empty() && k.len() <= 256)
                .take(200)
                .collect();
            let conn = state.db.lock().unwrap();
            let tx = conn.unchecked_transaction().map_err(internal_err)?;
            let rotated =
                db::set_keys(&tx, uid, &d.identity_key, &d.signing_key).map_err(internal_err)?;
            // 身份密钥轮换后旧 OTK 已被对端绑定到旧身份，必须一并作废
            if rotated {
                db::clear_one_time_keys(&tx, uid).map_err(internal_err)?;
            }
            db::insert_one_time_keys(&tx, uid, &keys).map_err(internal_err)?;
            tx.commit().map_err(internal_err)?;
            let otk_count = db::count_unused_one_time_keys(&conn, uid).map_err(internal_err)?;
            Ok(json!({ "otk_count": otk_count }))
        }

        "keys.fetch" => {
            let d: UserIdData = parse(frame)?;
            if !state.rate_window.allow(
                &format!("keys.fetch:{uid}"),
                KEY_FETCH_MAX,
                KEY_FETCH_WINDOW,
            ) {
                return Err(CmdErr::new(
                    "RATE_LIMITED",
                    "too many key requests, slow down",
                ));
            }
            let conn = state.db.lock().unwrap();
            if !db::are_contacts(&conn, uid, &d.user_id).map_err(internal_err)? {
                return Err(CmdErr::new(
                    "NOT_CONTACT",
                    "you can only fetch keys of contacts",
                ));
            }
            if db::is_blocked(&conn, uid, &d.user_id).map_err(internal_err)? {
                return Err(CmdErr::new("BLOCKED", "keys unavailable"));
            }
            let row = db::find_user_by_id(&conn, &d.user_id)
                .map_err(internal_err)?
                .ok_or_else(|| CmdErr::new("USER_NOT_FOUND", "user not found"))?;
            let (Some(identity_key), Some(signing_key)) = (row.identity_key, row.signing_key)
            else {
                return Err(CmdErr::new(
                    "KEY_NOT_FOUND",
                    "contact has not published keys",
                ));
            };
            let one_time_key = db::take_one_time_key(&conn, &d.user_id)
                .map_err(internal_err)?
                .ok_or_else(|| CmdErr::new("OTK_EXHAUSTED", "no one-time keys left"))?;
            Ok(serde_json::to_value(KeyBundle {
                user_id: d.user_id,
                identity_key,
                signing_key,
                one_time_key,
            })
            .unwrap())
        }

        "contacts.add" => {
            let d: UserIdData = parse(frame)?;
            if d.user_id == uid {
                return Err(CmdErr::bad("cannot add yourself"));
            }
            let (target_public, me_public) = {
                let conn = state.db.lock().unwrap();
                let target = db::find_user_by_id(&conn, &d.user_id)
                    .map_err(internal_err)?
                    .ok_or_else(|| CmdErr::new("USER_NOT_FOUND", "user not found"))?;
                db::add_contact(&conn, uid, &d.user_id, auth::now_ms()).map_err(internal_err)?;
                let me = db::find_user_by_id(&conn, uid)
                    .map_err(internal_err)?
                    .map(|r| r.to_public());
                (target.to_public(), me)
            };
            let mut target_public = target_public;
            target_public.online = state.is_online(&d.user_id);
            if let Some(mut me) = me_public {
                me.online = true;
                let ev = ContactEvent { user: me };
                state.send_to_user(
                    &d.user_id,
                    event("contact.added", serde_json::to_value(ev).unwrap()),
                );
            }
            Ok(json!({ "contact": serde_json::to_value(target_public).unwrap() }))
        }

        "contacts.remove" => {
            let d: UserIdData = parse(frame)?;
            {
                let conn = state.db.lock().unwrap();
                db::remove_contact(&conn, uid, &d.user_id).map_err(internal_err)?;
            }
            let ev = ContactRemovedEvent {
                user_id: uid.to_string(),
            };
            state.send_to_user(
                &d.user_id,
                event("contact.removed", serde_json::to_value(ev).unwrap()),
            );
            Ok(json!({ "ok": true }))
        }

        "contacts.list" => {
            let mut contacts = {
                let conn = state.db.lock().unwrap();
                db::contacts_of(&conn, uid).map_err(internal_err)?
            };
            for c in &mut contacts {
                c.online = state.is_online(&c.id);
            }
            Ok(serde_json::to_value(ContactsReply { contacts }).unwrap())
        }

        "users.search" => {
            let d: SearchData = parse(frame)?;
            let q = d.query.trim();
            if q.is_empty() {
                return Ok(serde_json::to_value(UsersReply { users: vec![] }).unwrap());
            }
            let mut users = {
                let conn = state.db.lock().unwrap();
                db::search_users(&conn, q, uid, 20).map_err(internal_err)?
            };
            for u in &mut users {
                u.online = state.is_online(&u.id);
            }
            Ok(serde_json::to_value(UsersReply { users }).unwrap())
        }

        "message.send" => {
            let d: SendData = parse(frame)?;
            if d.client_msg_id.is_empty() || d.client_msg_id.len() > 64 {
                return Err(CmdErr::bad("invalid client_msg_id"));
            }
            if d.to == uid {
                return Err(CmdErr::bad("cannot send to yourself"));
            }
            if d.envelope_kind != "prekey" && d.envelope_kind != "olm" {
                return Err(CmdErr::bad("envelope_kind must be prekey or olm"));
            }
            if d.envelope.is_empty() {
                return Err(CmdErr::bad("empty envelope"));
            }
            if d.envelope.len() > MAX_ENVELOPE_BYTES {
                return Err(CmdErr::new("PAYLOAD_TOO_LARGE", "envelope too large"));
            }
            let conversation = conversation_id(uid, &d.to);
            let now = auth::now_ms();
            let conn = state.db.lock().unwrap();
            if db::find_user_by_id(&conn, &d.to)
                .map_err(internal_err)?
                .is_none()
            {
                return Err(CmdErr::new("USER_NOT_FOUND", "user not found"));
            }
            if !db::are_contacts(&conn, uid, &d.to).map_err(internal_err)? {
                return Err(CmdErr::new("NOT_CONTACT", "you can only message contacts"));
            }
            if db::is_blocked(&conn, uid, &d.to).map_err(internal_err)? {
                return Err(CmdErr::new("BLOCKED", "messaging blocked"));
            }
            let (message_id, created_at, is_new) = db::insert_message(
                &conn,
                &db::NewMessage {
                    client_msg_id: &d.client_msg_id,
                    conversation_id: &conversation,
                    sender_id: uid,
                    receiver_id: &d.to,
                    envelope_kind: &d.envelope_kind,
                    envelope: &d.envelope,
                    created_at: now,
                },
            )
            .map_err(internal_err)?;
            if is_new {
                let ev = NewMessageEvent {
                    message_id,
                    client_msg_id: d.client_msg_id.clone(),
                    from: uid.to_string(),
                    envelope_kind: d.envelope_kind.clone(),
                    envelope: d.envelope.clone(),
                    created_at,
                };
                // 持 DB 锁入队，保证同一接收者的事件顺序等于自增 id 顺序
                state.send_to_user(
                    &d.to,
                    event("message.new", serde_json::to_value(ev).unwrap()),
                );
            }
            Ok(serde_json::to_value(SendReply {
                message_id,
                created_at,
            })
            .unwrap())
        }

        "sync" => {
            let d: SyncData = parse(frame)?;
            let after_id = d.after_id.unwrap_or(0).max(0);
            let limit = d.limit.unwrap_or(500).clamp(1, 500) as i64;
            let conn = state.db.lock().unwrap();
            let mut messages =
                db::messages_after(&conn, uid, after_id, limit + 1).map_err(internal_err)?;
            let has_more = messages.len() as i64 > limit;
            messages.truncate(limit as usize);
            Ok(serde_json::to_value(SyncReply { messages, has_more }).unwrap())
        }

        "message.read" => {
            let d: ReadData = parse(frame)?;
            let Some(peer) = peer_of(&d.conversation_id, uid) else {
                return Err(CmdErr::bad("conversation_id does not involve you"));
            };
            let updated = {
                let conn = state.db.lock().unwrap();
                db::mark_read(&conn, uid, &d.conversation_id, d.up_to_id, auth::now_ms())
                    .map_err(internal_err)?
            };
            if updated > 0 {
                let ev = ReadEvent {
                    conversation_id: d.conversation_id,
                    up_to_id: d.up_to_id,
                    by: uid.to_string(),
                };
                state.send_to_user(
                    &peer,
                    event("message.read", serde_json::to_value(ev).unwrap()),
                );
            }
            Ok(serde_json::to_value(ReadReply { updated }).unwrap())
        }

        "typing" => {
            let d: TypingData = parse(frame)?;
            let deliver = {
                let conn = state.db.lock().unwrap();
                let exists = db::find_user_by_id(&conn, &d.to)
                    .map_err(internal_err)?
                    .is_some();
                let blocked = if exists {
                    db::is_blocked(&conn, uid, &d.to).map_err(internal_err)?
                } else {
                    false
                };
                exists && !blocked
            };
            if deliver {
                let ev = TypingEvent {
                    from: uid.to_string(),
                    active: d.active,
                };
                state.send_to_user(&d.to, event("typing", serde_json::to_value(ev).unwrap()));
            }
            Ok(json!({ "ok": true }))
        }

        "block.add" => {
            let d: UserIdData = parse(frame)?;
            {
                let conn = state.db.lock().unwrap();
                db::insert_block(&conn, uid, &d.user_id).map_err(internal_err)?;
            }
            Ok(json!({ "ok": true }))
        }

        "block.remove" => {
            let d: UserIdData = parse(frame)?;
            {
                let conn = state.db.lock().unwrap();
                db::remove_block(&conn, uid, &d.user_id).map_err(internal_err)?;
            }
            Ok(json!({ "ok": true }))
        }

        "blocks.list" => {
            let user_ids = {
                let conn = state.db.lock().unwrap();
                db::list_blocks(&conn, uid).map_err(internal_err)?
            };
            Ok(json!({ "user_ids": user_ids }))
        }

        "profile.update" => {
            let d: ProfileUpdateData = parse(frame)?;
            let display_name = d.display_name.as_deref().map(str::trim);
            if let Some(name) = display_name {
                if name.is_empty() || name.chars().count() > 64 {
                    return Err(CmdErr::bad("invalid display_name"));
                }
            }
            if let Some(sig) = &d.signature {
                if sig.chars().count() > 128 {
                    return Err(CmdErr::bad("signature too long"));
                }
            }
            if let Some(av) = &d.avatar {
                if av.len() > 256 * 1024 {
                    return Err(CmdErr::new("PAYLOAD_TOO_LARGE", "avatar too large"));
                }
            }
            let conn = state.db.lock().unwrap();
            db::update_profile(
                &conn,
                uid,
                display_name,
                d.avatar.as_deref(),
                d.signature.as_deref(),
            )
            .map_err(internal_err)?;
            let mut user = db::find_user_by_id(&conn, uid)
                .map_err(internal_err)?
                .ok_or_else(|| CmdErr::new("USER_NOT_FOUND", "user not found"))?
                .to_public();
            drop(conn);
            user.online = state.is_online(uid);
            Ok(serde_json::to_value(user).unwrap())
        }

        other => Err(CmdErr::bad(format!("unknown command: {other}"))),
    }
}
