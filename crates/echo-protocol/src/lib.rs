//! Echo wire protocol: JSON-over-WebSocket frames + shared payload DTOs.
//! Single source of truth for echo-server (Rust) and the Swift client mirror.

use serde::{Deserialize, Serialize};
use serde_json::Value;

pub const PROTOCOL_VERSION: u32 = 1;
pub const MAX_FRAME_BYTES: usize = 1024 * 1024;
pub const MAX_ENVELOPE_BYTES: usize = 512 * 1024;

pub const KNOWN_COMMANDS: &[&str] = &[
    "auth",
    "keys.publish",
    "keys.fetch",
    "contacts.add",
    "contacts.remove",
    "contacts.list",
    "users.search",
    "message.send",
    "sync",
    "message.read",
    "typing",
    "block.add",
    "block.remove",
    "blocks.list",
    "profile.update",
    "group.create",
    "group.update",
    "group.add_members",
    "group.remove_members",
    "group.leave",
    "groups.list",
    "group.send",
];

/// 群 id 前缀：与私聊会话 id（`min:max`）区分开
pub const GROUP_ID_PREFIX: &str = "g_";

pub fn is_group_id(id: &str) -> bool {
    id.starts_with(GROUP_ID_PREFIX)
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ClientFrame {
    pub id: String,
    #[serde(rename = "type")]
    pub kind: String,
    #[serde(default)]
    pub data: Value,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ApiError {
    pub code: String,
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ReplyFrame {
    #[serde(rename = "type")]
    pub kind: String,
    pub id: String,
    pub ok: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub data: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<ApiError>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct EventFrame {
    #[serde(rename = "type")]
    pub kind: String,
    pub event: String,
    pub data: Value,
}

pub fn reply_ok(id: &str, data: Value) -> String {
    serde_json::to_string(&ReplyFrame {
        kind: "reply".into(),
        id: id.into(),
        ok: true,
        data: Some(data),
        error: None,
    })
    .expect("serialize reply")
}

pub fn reply_err(id: &str, code: &str, message: &str) -> String {
    serde_json::to_string(&ReplyFrame {
        kind: "reply".into(),
        id: id.into(),
        ok: false,
        data: None,
        error: Some(ApiError {
            code: code.into(),
            message: message.into(),
        }),
    })
    .expect("serialize error reply")
}

pub fn event(name: &str, data: Value) -> String {
    serde_json::to_string(&EventFrame {
        kind: "event".into(),
        event: name.into(),
        data,
    })
    .expect("serialize event")
}

impl ReplyFrame {
    pub fn parse(text: &str) -> Option<ReplyFrame> {
        serde_json::from_str::<ReplyFrame>(text)
            .ok()
            .filter(|f| f.kind == "reply" && !f.id.is_empty())
    }
}

impl EventFrame {
    pub fn parse(text: &str) -> Option<EventFrame> {
        serde_json::from_str::<EventFrame>(text)
            .ok()
            .filter(|f| f.kind == "event" && !f.event.is_empty())
    }
}

pub fn parse_client_frame(text: &str) -> Result<ClientFrame, String> {
    if text.len() > MAX_FRAME_BYTES {
        return Err("frame too large".into());
    }
    let frame: ClientFrame =
        serde_json::from_str(text).map_err(|e| format!("invalid frame: {e}"))?;
    if frame.id.is_empty() {
        return Err("missing id".into());
    }
    if !KNOWN_COMMANDS.contains(&frame.kind.as_str()) {
        return Err(format!("unknown command: {}", frame.kind));
    }
    Ok(frame)
}

pub fn is_valid_username(s: &str) -> bool {
    (3..=20).contains(&s.chars().count())
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
}

pub fn is_valid_password(s: &str) -> bool {
    (6..=72).contains(&s.len())
}

pub fn conversation_id(a: &str, b: &str) -> String {
    if a <= b {
        format!("{a}:{b}")
    } else {
        format!("{b}:{a}")
    }
}

pub fn peer_of(conversation_id: &str, me: &str) -> Option<String> {
    let (a, b) = conversation_id.split_once(':')?;
    if a == me {
        Some(b.to_string())
    } else if b == me {
        Some(a.to_string())
    } else {
        None
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct UserPublic {
    pub id: String,
    pub username: String,
    pub display_name: String,
    #[serde(default)]
    pub avatar: Option<String>,
    #[serde(default)]
    pub signature: Option<String>,
    #[serde(default)]
    pub online: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct AuthData {
    pub token: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct AuthOkData {
    pub user: UserPublic,
    pub contacts: Vec<UserPublic>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct KeyPublishData {
    pub identity_key: String,
    pub signing_key: String,
    #[serde(default)]
    pub one_time_keys: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct UserIdData {
    pub user_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct KeyBundle {
    pub user_id: String,
    pub identity_key: String,
    pub signing_key: String,
    pub one_time_key: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SearchData {
    pub query: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SendData {
    pub client_msg_id: String,
    pub to: String,
    pub envelope_kind: String,
    pub envelope: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SyncData {
    #[serde(default)]
    pub after_id: Option<i64>,
    #[serde(default)]
    pub limit: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct MessageDto {
    pub id: i64,
    #[serde(default)]
    pub client_msg_id: Option<String>,
    pub from: String,
    pub to: String,
    pub envelope_kind: String,
    pub envelope: String,
    pub created_at: i64,
    #[serde(default)]
    pub read_at: Option<i64>,
    /// 群消息所属的群 id；私聊为 None
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SyncReply {
    pub messages: Vec<MessageDto>,
    pub has_more: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct NewMessageEvent {
    pub message_id: i64,
    pub client_msg_id: String,
    pub from: String,
    pub envelope_kind: String,
    pub envelope: String,
    pub created_at: i64,
    /// 群消息所属的群 id；私聊为 None
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ReadData {
    pub conversation_id: String,
    pub up_to_id: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ReadEvent {
    pub conversation_id: String,
    pub up_to_id: i64,
    pub by: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TypingData {
    pub to: String,
    pub active: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TypingEvent {
    pub from: String,
    pub active: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PresenceEvent {
    pub user_id: String,
    pub online: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ContactEvent {
    pub user: UserPublic,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ContactRemovedEvent {
    pub user_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ProfileUpdateData {
    #[serde(default)]
    pub display_name: Option<String>,
    #[serde(default)]
    pub avatar: Option<String>,
    #[serde(default)]
    pub signature: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ContactsReply {
    pub contacts: Vec<UserPublic>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct UsersReply {
    pub users: Vec<UserPublic>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SendReply {
    pub message_id: i64,
    pub created_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ReadReply {
    pub updated: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupDto {
    pub id: String,
    pub name: String,
    pub owner_id: String,
    pub members: Vec<UserPublic>,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupCreateData {
    #[serde(default)]
    pub name: Option<String>,
    pub member_ids: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupUpdateData {
    pub group_id: String,
    pub name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupMembersData {
    pub group_id: String,
    pub user_ids: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupIdData {
    pub group_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupReply {
    pub group: GroupDto,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupsReply {
    pub groups: Vec<GroupDto>,
}

/// 群消息按成员逐个扇出的密文信封（发件人自己那份只存本地）
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupEnvelope {
    pub to: String,
    pub envelope_kind: String,
    pub envelope: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupSendData {
    pub client_msg_id: String,
    pub group_id: String,
    pub envelopes: Vec<GroupEnvelope>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupEvent {
    pub group: GroupDto,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupRemovedEvent {
    pub group_id: String,
}

// Olm 密文内层载荷：只存在于客户端，服务端不可见。

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct FileRef {
    pub id: String,
    pub key: String,
    pub nonce: String,
    pub name: String,
    pub mime: String,
    pub size: u64,
    #[serde(default)]
    pub w: Option<u32>,
    #[serde(default)]
    pub h: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum MessagePayload {
    Text { text: String },
    Image { file: FileRef },
    File { file: FileRef },
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixtures_dir() -> std::path::PathBuf {
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../protocol/fixtures")
    }

    #[test]
    fn decodes_all_fixtures() {
        let dir = fixtures_dir();
        let mut seen = 0;
        for entry in std::fs::read_dir(&dir).unwrap() {
            let path = entry.unwrap().path();
            let name = path.file_name().unwrap().to_string_lossy().to_string();
            let text = std::fs::read_to_string(&path).unwrap();
            if name.starts_with("client_") {
                let frame = parse_client_frame(&text).unwrap_or_else(|e| panic!("{name}: {e}"));
                match frame.kind.as_str() {
                    "auth" => {
                        let d: AuthData = serde_json::from_value(frame.data).unwrap();
                        assert!(!d.token.is_empty());
                    }
                    "message.send" => {
                        let d: SendData = serde_json::from_value(frame.data).unwrap();
                        assert!(!d.client_msg_id.is_empty());
                    }
                    "group.send" => {
                        let d: GroupSendData = serde_json::from_value(frame.data).unwrap();
                        assert!(!d.envelopes.is_empty());
                        assert!(is_group_id(&d.group_id));
                    }
                    other => panic!("{name}: unexpected command {other}"),
                }
            } else if name.starts_with("reply_") {
                let frame = ReplyFrame::parse(&text).unwrap_or_else(|| panic!("{name}"));
                assert!(frame.ok);
                if frame.id == "1" {
                    let d: AuthOkData = serde_json::from_value(frame.data.unwrap()).unwrap();
                    assert_eq!(d.user.username, "alice");
                }
            } else if name.starts_with("event_") {
                let frame = EventFrame::parse(&text).unwrap_or_else(|| panic!("{name}"));
                match frame.event.as_str() {
                    "message.new" => {
                        let d: NewMessageEvent = serde_json::from_value(frame.data).unwrap();
                        assert_eq!(d.message_id, 42);
                        assert!(d.group_id.is_none());
                    }
                    "group.created" => {
                        let d: GroupEvent = serde_json::from_value(frame.data).unwrap();
                        assert!(!d.group.members.is_empty());
                        assert!(is_group_id(&d.group.id));
                    }
                    other => panic!("{name}: unexpected event {other}"),
                }
            } else if name.starts_with("payload_") {
                let p: MessagePayload = serde_json::from_str(&text).unwrap();
                match p {
                    MessagePayload::Text { text } => assert!(!text.is_empty()),
                    MessagePayload::Image { file } => {
                        assert_eq!(file.mime, "image/png");
                        assert_eq!(file.w, Some(800));
                    }
                    MessagePayload::File { file } => assert!(!file.name.is_empty()),
                }
            } else {
                continue;
            }
            seen += 1;
        }
        assert!(seen >= 6, "expected at least 6 fixtures, saw {seen}");
    }

    #[test]
    fn rejects_malformed_frames() {
        assert!(parse_client_frame("not json").is_err());
        assert!(parse_client_frame(r#"{"id":"","type":"auth","data":{}}"#).is_err());
        assert!(parse_client_frame(r#"{"id":"1","type":"nope","data":{}}"#).is_err());
        let huge = format!(
            r#"{{"id":"1","type":"auth","data":{{"token":"{}"}}}}"#,
            "a".repeat(MAX_FRAME_BYTES)
        );
        assert!(parse_client_frame(&huge).is_err());
    }

    #[test]
    fn reply_and_event_helpers_round_trip() {
        let ok = reply_ok("7", serde_json::json!({"x": 1}));
        let parsed = ReplyFrame::parse(&ok).unwrap();
        assert_eq!(parsed.id, "7");
        assert!(parsed.ok);
        let err = reply_err("8", "BAD_REQUEST", "oops");
        let parsed = ReplyFrame::parse(&err).unwrap();
        assert!(!parsed.ok);
        assert_eq!(parsed.error.unwrap().code, "BAD_REQUEST");
        let ev = event("presence", serde_json::json!({"user_id":"u","online":true}));
        let parsed = EventFrame::parse(&ev).unwrap();
        assert_eq!(parsed.event, "presence");
    }

    #[test]
    fn username_and_conversation_helpers() {
        assert!(is_valid_username("alice"));
        assert!(is_valid_username("a_b-1"));
        assert!(!is_valid_username("ab"));
        assert!(!is_valid_username("has space"));
        assert!(!is_valid_username("中文名字"));
        assert!(is_valid_password("secret1"));
        assert!(!is_valid_password("123"));

        let cid = conversation_id("user-b", "user-a");
        assert_eq!(cid, "user-a:user-b");
        assert_eq!(conversation_id("a", "b"), "a:b");
        assert_eq!(peer_of(&cid, "user-a").as_deref(), Some("user-b"));
        assert_eq!(peer_of(&cid, "user-b").as_deref(), Some("user-a"));
        assert_eq!(peer_of(&cid, "user-c"), None);
    }
}
