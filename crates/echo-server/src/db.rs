use echo_protocol::{GroupDto, MessageDto, UserPublic};
use rusqlite::{params, Connection, OptionalExtension};

const MESSAGES_TABLE: &str = "CREATE TABLE IF NOT EXISTS messages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            client_msg_id TEXT NOT NULL,
            conversation_id TEXT NOT NULL,
            sender_id TEXT NOT NULL,
            receiver_id TEXT NOT NULL,
            envelope_kind TEXT NOT NULL,
            envelope TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            read_at INTEGER,
            group_id TEXT,
            UNIQUE (sender_id, client_msg_id, receiver_id)
        );";

pub fn init_schema(conn: &Connection) -> rusqlite::Result<()> {
    conn.execute_batch(&format!(
        "CREATE TABLE IF NOT EXISTS users (
            id TEXT PRIMARY KEY,
            username TEXT NOT NULL UNIQUE COLLATE NOCASE,
            password_hash TEXT NOT NULL,
            display_name TEXT NOT NULL DEFAULT '',
            avatar TEXT,
            signature TEXT,
            identity_key TEXT,
            signing_key TEXT,
            created_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS tokens (
            token_hash TEXT PRIMARY KEY,
            user_id TEXT NOT NULL,
            expires_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS one_time_keys (
            user_id TEXT NOT NULL,
            key TEXT NOT NULL,
            used INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (user_id, key)
        );
        CREATE TABLE IF NOT EXISTS contacts (
            user_id TEXT NOT NULL,
            contact_id TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            PRIMARY KEY (user_id, contact_id)
        );
        CREATE TABLE IF NOT EXISTS blocks (
            user_id TEXT NOT NULL,
            blocked_id TEXT NOT NULL,
            PRIMARY KEY (user_id, blocked_id)
        );
        {MESSAGES_TABLE}
        CREATE INDEX IF NOT EXISTS idx_messages_conv ON messages(conversation_id, id);
        CREATE INDEX IF NOT EXISTS idx_messages_receiver ON messages(receiver_id, id);
        CREATE TABLE IF NOT EXISTS files (
            id TEXT PRIMARY KEY,
            owner_id TEXT NOT NULL,
            size INTEGER NOT NULL,
            created_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS groups (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            owner_id TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS group_members (
            group_id TEXT NOT NULL,
            user_id TEXT NOT NULL,
            joined_at INTEGER NOT NULL,
            PRIMARY KEY (group_id, user_id)
        );
        CREATE INDEX IF NOT EXISTS idx_group_members_user ON group_members(user_id);"
    ))?;
    migrate_messages_group_id(conn)
}

/// 老库的 messages 表没有 group_id 列，唯一约束还是 (sender_id, client_msg_id)；
/// 群消息扇出要给同一 client_msg_id 写多个接收者，只能重建表放宽为三列唯一。
fn migrate_messages_group_id(conn: &Connection) -> rusqlite::Result<()> {
    let mut has_group_id = false;
    {
        let mut stmt = conn.prepare("PRAGMA table_info(messages)")?;
        let cols = stmt.query_map([], |row| row.get::<_, String>(1))?;
        for col in cols {
            if col? == "group_id" {
                has_group_id = true;
            }
        }
    }
    if has_group_id {
        return Ok(());
    }
    conn.execute_batch(&format!(
        "BEGIN;
        ALTER TABLE messages RENAME TO messages_pre_groups;
        {MESSAGES_TABLE}
        INSERT INTO messages (id, client_msg_id, conversation_id, sender_id, receiver_id, envelope_kind, envelope, created_at, read_at, group_id)
            SELECT id, client_msg_id, conversation_id, sender_id, receiver_id, envelope_kind, envelope, created_at, read_at, NULL FROM messages_pre_groups;
        DROP TABLE messages_pre_groups;
        CREATE INDEX IF NOT EXISTS idx_messages_conv ON messages(conversation_id, id);
        CREATE INDEX IF NOT EXISTS idx_messages_receiver ON messages(receiver_id, id);
        COMMIT;"
    ))
}

#[derive(Debug, Clone)]
pub struct UserRow {
    pub id: String,
    pub username: String,
    pub password_hash: String,
    pub display_name: String,
    pub avatar: Option<String>,
    pub signature: Option<String>,
    pub identity_key: Option<String>,
    pub signing_key: Option<String>,
}

impl UserRow {
    pub fn to_public(&self) -> UserPublic {
        UserPublic {
            id: self.id.clone(),
            username: self.username.clone(),
            display_name: self.display_name.clone(),
            avatar: self.avatar.clone(),
            signature: self.signature.clone(),
            online: false,
        }
    }
}

fn row_to_user(row: &rusqlite::Row<'_>) -> rusqlite::Result<UserRow> {
    Ok(UserRow {
        id: row.get(0)?,
        username: row.get(1)?,
        password_hash: row.get(2)?,
        display_name: row.get(3)?,
        avatar: row.get(4)?,
        signature: row.get(5)?,
        identity_key: row.get(6)?,
        signing_key: row.get(7)?,
    })
}

const USER_COLS: &str =
    "id, username, password_hash, display_name, avatar, signature, identity_key, signing_key";

pub fn find_user_by_username(
    conn: &Connection,
    username: &str,
) -> rusqlite::Result<Option<UserRow>> {
    conn.query_row(
        &format!("SELECT {USER_COLS} FROM users WHERE username = ?1"),
        params![username],
        row_to_user,
    )
    .optional()
}

pub fn find_user_by_id(conn: &Connection, id: &str) -> rusqlite::Result<Option<UserRow>> {
    conn.query_row(
        &format!("SELECT {USER_COLS} FROM users WHERE id = ?1"),
        params![id],
        row_to_user,
    )
    .optional()
}

pub fn insert_user(
    conn: &Connection,
    id: &str,
    username: &str,
    password_hash: &str,
    display_name: &str,
    created_at: i64,
) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT INTO users (id, username, password_hash, display_name, created_at) VALUES (?1, ?2, ?3, ?4, ?5)",
        params![id, username, password_hash, display_name, created_at],
    )?;
    Ok(())
}

/// 写入/更新身份密钥，返回身份密钥是否发生变化。
pub fn set_keys(
    conn: &Connection,
    user_id: &str,
    identity_key: &str,
    signing_key: &str,
) -> rusqlite::Result<bool> {
    let old: Option<(Option<String>, Option<String>)> = conn
        .query_row(
            "SELECT identity_key, signing_key FROM users WHERE id = ?1",
            params![user_id],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()?;
    let rotated = old.is_some_and(|(ik, sk)| {
        (ik.is_some() && ik.as_deref() != Some(identity_key))
            || (sk.is_some() && sk.as_deref() != Some(signing_key))
    });
    conn.execute(
        "UPDATE users SET identity_key = ?2, signing_key = ?3 WHERE id = ?1",
        params![user_id, identity_key, signing_key],
    )?;
    Ok(rotated)
}

pub fn clear_one_time_keys(conn: &Connection, user_id: &str) -> rusqlite::Result<()> {
    conn.execute(
        "DELETE FROM one_time_keys WHERE user_id = ?1",
        params![user_id],
    )?;
    Ok(())
}

pub fn update_profile(
    conn: &Connection,
    user_id: &str,
    display_name: Option<&str>,
    avatar: Option<&str>,
    signature: Option<&str>,
) -> rusqlite::Result<()> {
    if let Some(v) = display_name {
        conn.execute(
            "UPDATE users SET display_name = ?2 WHERE id = ?1",
            params![user_id, v],
        )?;
    }
    if let Some(v) = avatar {
        conn.execute(
            "UPDATE users SET avatar = ?2 WHERE id = ?1",
            params![user_id, v],
        )?;
    }
    if let Some(v) = signature {
        conn.execute(
            "UPDATE users SET signature = ?2 WHERE id = ?1",
            params![user_id, v],
        )?;
    }
    Ok(())
}

pub fn insert_one_time_keys(
    conn: &Connection,
    user_id: &str,
    keys: &[String],
) -> rusqlite::Result<()> {
    let mut stmt =
        conn.prepare("INSERT OR IGNORE INTO one_time_keys (user_id, key) VALUES (?1, ?2)")?;
    for key in keys {
        stmt.execute(params![user_id, key])?;
    }
    Ok(())
}

pub fn count_unused_one_time_keys(conn: &Connection, user_id: &str) -> rusqlite::Result<i64> {
    conn.query_row(
        "SELECT COUNT(*) FROM one_time_keys WHERE user_id = ?1 AND used = 0",
        params![user_id],
        |row| row.get(0),
    )
}

pub fn take_one_time_key(conn: &Connection, user_id: &str) -> rusqlite::Result<Option<String>> {
    let key: Option<String> = conn
        .query_row(
            "SELECT key FROM one_time_keys WHERE user_id = ?1 AND used = 0 ORDER BY rowid LIMIT 1",
            params![user_id],
            |row| row.get(0),
        )
        .optional()?;
    if let Some(k) = &key {
        conn.execute(
            "DELETE FROM one_time_keys WHERE user_id = ?1 AND key = ?2",
            params![user_id, k],
        )?;
    }
    Ok(key)
}

pub fn add_contact(conn: &Connection, a: &str, b: &str, now: i64) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT OR IGNORE INTO contacts (user_id, contact_id, created_at) VALUES (?1, ?2, ?3)",
        params![a, b, now],
    )?;
    conn.execute(
        "INSERT OR IGNORE INTO contacts (user_id, contact_id, created_at) VALUES (?1, ?2, ?3)",
        params![b, a, now],
    )?;
    Ok(())
}

pub fn remove_contact(conn: &Connection, a: &str, b: &str) -> rusqlite::Result<()> {
    conn.execute(
        "DELETE FROM contacts WHERE (user_id = ?1 AND contact_id = ?2) OR (user_id = ?2 AND contact_id = ?1)",
        params![a, b],
    )?;
    Ok(())
}

pub fn are_contacts(conn: &Connection, a: &str, b: &str) -> rusqlite::Result<bool> {
    let n: i64 = conn.query_row(
        "SELECT COUNT(*) FROM contacts WHERE user_id = ?1 AND contact_id = ?2",
        params![a, b],
        |row| row.get(0),
    )?;
    Ok(n > 0)
}

pub fn contacts_of(conn: &Connection, user_id: &str) -> rusqlite::Result<Vec<UserPublic>> {
    let mut stmt = conn.prepare(&format!(
        "SELECT {} FROM users u JOIN contacts c ON c.contact_id = u.id WHERE c.user_id = ?1 ORDER BY c.created_at ASC",
        USER_COLS
            .split(", ")
            .map(|col| format!("u.{col}"))
            .collect::<Vec<_>>()
            .join(", ")
    ))?;
    let rows = stmt.query_map(params![user_id], row_to_user)?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?.to_public());
    }
    Ok(out)
}

pub fn insert_block(conn: &Connection, user_id: &str, blocked_id: &str) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT OR IGNORE INTO blocks (user_id, blocked_id) VALUES (?1, ?2)",
        params![user_id, blocked_id],
    )?;
    Ok(())
}

pub fn remove_block(conn: &Connection, user_id: &str, blocked_id: &str) -> rusqlite::Result<()> {
    conn.execute(
        "DELETE FROM blocks WHERE user_id = ?1 AND blocked_id = ?2",
        params![user_id, blocked_id],
    )?;
    Ok(())
}

pub fn list_blocks(conn: &Connection, user_id: &str) -> rusqlite::Result<Vec<String>> {
    let mut stmt = conn.prepare("SELECT blocked_id FROM blocks WHERE user_id = ?1")?;
    let rows = stmt.query_map(params![user_id], |row| row.get(0))?;
    rows.collect()
}

/// 任一方向有屏蔽即视为不可送达。
pub fn is_blocked(conn: &Connection, a: &str, b: &str) -> rusqlite::Result<bool> {
    let n: i64 = conn.query_row(
        "SELECT COUNT(*) FROM blocks WHERE (user_id = ?1 AND blocked_id = ?2) OR (user_id = ?2 AND blocked_id = ?1)",
        params![a, b],
        |row| row.get(0),
    )?;
    Ok(n > 0)
}

pub fn search_users(
    conn: &Connection,
    query: &str,
    exclude_id: &str,
    limit: i64,
) -> rusqlite::Result<Vec<UserPublic>> {
    let escaped = query
        .replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_");
    let pattern = format!("%{escaped}%");
    let mut stmt = conn.prepare(&format!(
        "SELECT {USER_COLS} FROM users WHERE id != ?2 AND (username LIKE ?1 ESCAPE '\\' OR display_name LIKE ?1 ESCAPE '\\') ORDER BY username ASC LIMIT ?3"
    ))?;
    let rows = stmt.query_map(params![pattern, exclude_id, limit], row_to_user)?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?.to_public());
    }
    Ok(out)
}

pub struct NewMessage<'a> {
    pub client_msg_id: &'a str,
    pub conversation_id: &'a str,
    pub sender_id: &'a str,
    pub receiver_id: &'a str,
    pub envelope_kind: &'a str,
    pub envelope: &'a str,
    pub created_at: i64,
    pub group_id: Option<&'a str>,
}

/// 幂等：同一 (sender_id, client_msg_id, receiver_id) 重复提交返回已有记录且 is_new=false。
pub fn insert_message(
    conn: &Connection,
    msg: &NewMessage<'_>,
) -> rusqlite::Result<(i64, i64, bool)> {
    let changed = conn.execute(
        "INSERT OR IGNORE INTO messages (client_msg_id, conversation_id, sender_id, receiver_id, envelope_kind, envelope, created_at, group_id)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
        params![
            msg.client_msg_id,
            msg.conversation_id,
            msg.sender_id,
            msg.receiver_id,
            msg.envelope_kind,
            msg.envelope,
            msg.created_at,
            msg.group_id
        ],
    )?;
    let (id, ts): (i64, i64) = conn.query_row(
        "SELECT id, created_at FROM messages WHERE sender_id = ?1 AND client_msg_id = ?2 AND receiver_id = ?3",
        params![msg.sender_id, msg.client_msg_id, msg.receiver_id],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    Ok((id, ts, changed > 0))
}

pub fn messages_after(
    conn: &Connection,
    receiver_id: &str,
    after_id: i64,
    limit: i64,
) -> rusqlite::Result<Vec<MessageDto>> {
    let mut stmt = conn.prepare(
        "SELECT id, client_msg_id, sender_id, receiver_id, envelope_kind, envelope, created_at, read_at, group_id
         FROM messages WHERE receiver_id = ?1 AND id > ?2 ORDER BY id ASC LIMIT ?3",
    )?;
    let rows = stmt.query_map(params![receiver_id, after_id, limit], |row| {
        Ok(MessageDto {
            id: row.get(0)?,
            client_msg_id: Some(row.get(1)?),
            from: row.get(2)?,
            to: row.get(3)?,
            envelope_kind: row.get(4)?,
            envelope: row.get(5)?,
            created_at: row.get(6)?,
            read_at: row.get(7)?,
            group_id: row.get(8)?,
        })
    })?;
    rows.collect()
}

pub fn mark_read(
    conn: &Connection,
    receiver_id: &str,
    conversation_id: &str,
    up_to_id: i64,
    now: i64,
) -> rusqlite::Result<u32> {
    let n = conn.execute(
        "UPDATE messages SET read_at = ?4 WHERE receiver_id = ?1 AND conversation_id = ?2 AND id <= ?3 AND read_at IS NULL",
        params![receiver_id, conversation_id, up_to_id, now],
    )?;
    Ok(n as u32)
}

pub fn store_token(
    conn: &Connection,
    token_hash: &str,
    user_id: &str,
    expires_at: i64,
) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT INTO tokens (token_hash, user_id, expires_at) VALUES (?1, ?2, ?3)",
        params![token_hash, user_id, expires_at],
    )?;
    Ok(())
}

pub fn user_id_for_token(
    conn: &Connection,
    token_hash: &str,
    now: i64,
) -> rusqlite::Result<Option<String>> {
    conn.query_row(
        "SELECT user_id FROM tokens WHERE token_hash = ?1 AND expires_at > ?2",
        params![token_hash, now],
        |row| row.get(0),
    )
    .optional()
}

/// 有效 token 对应的用户与过期时间。
pub fn token_session(
    conn: &Connection,
    token_hash: &str,
    now: i64,
) -> rusqlite::Result<Option<(String, i64)>> {
    conn.query_row(
        "SELECT user_id, expires_at FROM tokens WHERE token_hash = ?1 AND expires_at > ?2",
        params![token_hash, now],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )
    .optional()
}

pub fn delete_token(conn: &Connection, token_hash: &str) -> rusqlite::Result<()> {
    conn.execute(
        "DELETE FROM tokens WHERE token_hash = ?1",
        params![token_hash],
    )?;
    Ok(())
}

pub fn insert_file(
    conn: &Connection,
    id: &str,
    owner_id: &str,
    size: i64,
    created_at: i64,
) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT INTO files (id, owner_id, size, created_at) VALUES (?1, ?2, ?3, ?4)",
        params![id, owner_id, size, created_at],
    )?;
    Ok(())
}

pub fn find_file(conn: &Connection, id: &str) -> rusqlite::Result<Option<(String, i64)>> {
    conn.query_row(
        "SELECT owner_id, size FROM files WHERE id = ?1",
        params![id],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )
    .optional()
}

pub struct GroupRow {
    pub id: String,
    pub name: String,
    pub owner_id: String,
    pub created_at: i64,
    pub updated_at: i64,
}

pub fn insert_group(
    conn: &Connection,
    id: &str,
    name: &str,
    owner_id: &str,
    member_ids: &[String],
    now: i64,
) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT INTO groups (id, name, owner_id, created_at, updated_at) VALUES (?1, ?2, ?3, ?4, ?4)",
        params![id, name, owner_id, now],
    )?;
    let mut stmt = conn.prepare(
        "INSERT OR IGNORE INTO group_members (group_id, user_id, joined_at) VALUES (?1, ?2, ?3)",
    )?;
    stmt.execute(params![id, owner_id, now])?;
    for member in member_ids {
        stmt.execute(params![id, member, now])?;
    }
    Ok(())
}

pub fn find_group(conn: &Connection, group_id: &str) -> rusqlite::Result<Option<GroupRow>> {
    conn.query_row(
        "SELECT id, name, owner_id, created_at, updated_at FROM groups WHERE id = ?1",
        params![group_id],
        |row| {
            Ok(GroupRow {
                id: row.get(0)?,
                name: row.get(1)?,
                owner_id: row.get(2)?,
                created_at: row.get(3)?,
                updated_at: row.get(4)?,
            })
        },
    )
    .optional()
}

pub fn group_member_ids(conn: &Connection, group_id: &str) -> rusqlite::Result<Vec<String>> {
    let mut stmt = conn.prepare(
        "SELECT user_id FROM group_members WHERE group_id = ?1 ORDER BY joined_at ASC, user_id ASC",
    )?;
    let rows = stmt.query_map(params![group_id], |row| row.get(0))?;
    rows.collect()
}

pub fn is_group_member(conn: &Connection, group_id: &str, user_id: &str) -> rusqlite::Result<bool> {
    let n: i64 = conn.query_row(
        "SELECT COUNT(*) FROM group_members WHERE group_id = ?1 AND user_id = ?2",
        params![group_id, user_id],
        |row| row.get(0),
    )?;
    Ok(n > 0)
}

pub fn group_member_public(conn: &Connection, group_id: &str) -> rusqlite::Result<Vec<UserPublic>> {
    let cols = USER_COLS
        .split(", ")
        .map(|col| format!("u.{col}"))
        .collect::<Vec<_>>()
        .join(", ");
    let mut stmt = conn.prepare(&format!(
        "SELECT {cols} FROM users u JOIN group_members m ON m.user_id = u.id WHERE m.group_id = ?1 ORDER BY m.joined_at ASC, u.id ASC"
    ))?;
    let rows = stmt.query_map(params![group_id], row_to_user)?;
    let mut out = Vec::new();
    for r in rows {
        out.push(r?.to_public());
    }
    Ok(out)
}

pub fn group_dto(conn: &Connection, group_id: &str) -> rusqlite::Result<Option<GroupDto>> {
    let Some(row) = find_group(conn, group_id)? else {
        return Ok(None);
    };
    let members = group_member_public(conn, group_id)?;
    Ok(Some(GroupDto {
        id: row.id,
        name: row.name,
        owner_id: row.owner_id,
        members,
        created_at: row.created_at,
        updated_at: row.updated_at,
    }))
}

pub fn groups_of_user(conn: &Connection, user_id: &str) -> rusqlite::Result<Vec<GroupDto>> {
    let ids: Vec<String> = {
        let mut stmt = conn.prepare(
            "SELECT g.id FROM groups g JOIN group_members m ON m.group_id = g.id WHERE m.user_id = ?1 ORDER BY g.updated_at DESC, g.id ASC",
        )?;
        let rows = stmt.query_map(params![user_id], |row| row.get(0))?;
        rows.collect::<Result<_, _>>()?
    };
    let mut out = Vec::new();
    for id in ids {
        if let Some(dto) = group_dto(conn, &id)? {
            out.push(dto);
        }
    }
    Ok(out)
}

pub fn rename_group(
    conn: &Connection,
    group_id: &str,
    name: &str,
    now: i64,
) -> rusqlite::Result<()> {
    conn.execute(
        "UPDATE groups SET name = ?2, updated_at = ?3 WHERE id = ?1",
        params![group_id, name, now],
    )?;
    Ok(())
}

pub fn set_group_owner(
    conn: &Connection,
    group_id: &str,
    owner_id: &str,
    now: i64,
) -> rusqlite::Result<()> {
    conn.execute(
        "UPDATE groups SET owner_id = ?2, updated_at = ?3 WHERE id = ?1",
        params![group_id, owner_id, now],
    )?;
    Ok(())
}

pub fn add_group_members(
    conn: &Connection,
    group_id: &str,
    user_ids: &[String],
    now: i64,
) -> rusqlite::Result<usize> {
    let added = {
        let mut stmt = conn.prepare(
            "INSERT OR IGNORE INTO group_members (group_id, user_id, joined_at) VALUES (?1, ?2, ?3)",
        )?;
        let mut added = 0;
        for user_id in user_ids {
            added += stmt.execute(params![group_id, user_id, now])?;
        }
        added
    };
    if added > 0 {
        conn.execute(
            "UPDATE groups SET updated_at = ?2 WHERE id = ?1",
            params![group_id, now],
        )?;
    }
    Ok(added)
}

pub fn remove_group_member(
    conn: &Connection,
    group_id: &str,
    user_id: &str,
    now: i64,
) -> rusqlite::Result<()> {
    conn.execute(
        "DELETE FROM group_members WHERE group_id = ?1 AND user_id = ?2",
        params![group_id, user_id],
    )?;
    conn.execute(
        "UPDATE groups SET updated_at = ?2 WHERE id = ?1",
        params![group_id, now],
    )?;
    Ok(())
}

pub fn delete_group(conn: &Connection, group_id: &str) -> rusqlite::Result<()> {
    conn.execute(
        "DELETE FROM group_members WHERE group_id = ?1",
        params![group_id],
    )?;
    conn.execute("DELETE FROM groups WHERE id = ?1", params![group_id])?;
    Ok(())
}

/// 两人是否同属至少一个群（群成员之间允许互取密钥建立 Olm 会话）。
pub fn shares_group(conn: &Connection, a: &str, b: &str) -> rusqlite::Result<bool> {
    let n: i64 = conn.query_row(
        "SELECT COUNT(*) FROM group_members g1 JOIN group_members g2 ON g2.group_id = g1.group_id WHERE g1.user_id = ?1 AND g2.user_id = ?2",
        params![a, b],
        |row| row.get(0),
    )?;
    Ok(n > 0)
}
