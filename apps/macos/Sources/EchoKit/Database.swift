import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

func nowMillis() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1000)
}

public struct DatabaseError: Error, LocalizedError, Equatable {
    public let message: String

    public var errorDescription: String? { message }
}

public struct StoredAccount: Equatable, Sendable {
    public let identityKey: String
    public let signingKey: String
    public let pickle: JSONValue

    public init(identityKey: String, signingKey: String, pickle: JSONValue) {
        self.identityKey = identityKey
        self.signingKey = signingKey
        self.pickle = pickle
    }
}

public struct StoredMessage: Equatable, Sendable, Identifiable {
    public enum Direction: String, Sendable {
        case incoming = "in"
        case outgoing = "out"
    }

    public enum Status: String, Sendable {
        case pending
        case sent
        case failed
        case received
    }

    public var localId: Int64
    public var clientMsgId: String
    public var serverId: Int64?
    public var peerId: String
    /// 群消息的真实发送者；私聊为 nil（发送者即 peerId / 我）
    public var senderId: String?
    public var direction: Direction
    public var payload: MessagePayload
    public var status: Status
    public var createdAt: Int64
    public var readAt: Int64?
    /// 出站消息加密时的信封；重发原样发送，避免棘轮已前进后对方解不出新会话
    public var envelope: String?
    public var envelopeKind: String?

    public var id: Int64 { localId }

    public init(
        localId: Int64 = 0,
        clientMsgId: String,
        serverId: Int64? = nil,
        peerId: String,
        senderId: String? = nil,
        direction: Direction,
        payload: MessagePayload,
        status: Status = .pending,
        createdAt: Int64,
        readAt: Int64? = nil,
        envelope: String? = nil,
        envelopeKind: String? = nil
    ) {
        self.localId = localId
        self.clientMsgId = clientMsgId
        self.serverId = serverId
        self.peerId = peerId
        self.senderId = senderId
        self.direction = direction
        self.payload = payload
        self.status = status
        self.createdAt = createdAt
        self.readAt = readAt
        self.envelope = envelope
        self.envelopeKind = envelopeKind
    }
}

public struct ConversationSummary: Equatable, Sendable, Identifiable {
    public var peerId: String
    public var lastMessage: StoredMessage?
    public var lastActivityAt: Int64
    public var unreadCount: Int

    public var id: String { peerId }
}

/// 会话级本地偏好：置顶与消息免打扰（只存本机）
public struct ConversationPrefs: Equatable, Sendable {
    public var pinned: Set<String> = []
    public var muted: Set<String> = []

    public init(pinned: Set<String> = [], muted: Set<String> = []) {
        self.pinned = pinned
        self.muted = muted
    }
}

/// 收藏是消息的本地快照：原会话删除后收藏仍在
public struct FavoriteItem: Equatable, Sendable, Identifiable {
    public let clientMsgId: String
    public let peerId: String
    public let senderId: String?
    public let direction: StoredMessage.Direction
    public let payload: MessagePayload
    public let createdAt: Int64
    public let favoritedAt: Int64

    public var id: String { clientMsgId }
}

/// 本地 SQLite 存储；敏感列（消息载荷、Olm pickle）以 AES-256-GCM 加密后落盘。
public final class EchoDB: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let key: Data
    private let lock = NSLock()

    private static let messageColumns = "local_id, client_msg_id, server_id, peer_id, direction, payload_enc, status, created_at, read_at, envelope, envelope_kind, sender_id"

    public init(path: String, key: Data) throws {
        guard key.count == 32 else { throw DatabaseError(message: "db key must be 32 bytes") }
        self.key = key
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let opened = db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite open failed"
            if let db { sqlite3_close(db) }
            throw DatabaseError(message: message)
        }
        handle = opened
        try exec("PRAGMA journal_mode = WAL")
        try exec("PRAGMA busy_timeout = 5000")
        try migrate()
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        sqlite3_close_v2(handle)
        handle = nil
    }

    // MARK: - Schema

    private func migrate() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS contacts (
            user_id TEXT PRIMARY KEY,
            username TEXT NOT NULL,
            display_name TEXT NOT NULL,
            avatar TEXT,
            signature TEXT,
            online INTEGER NOT NULL DEFAULT 0,
            identity_key TEXT,
            updated_at INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS messages (
            local_id INTEGER PRIMARY KEY AUTOINCREMENT,
            client_msg_id TEXT NOT NULL UNIQUE,
            server_id INTEGER,
            peer_id TEXT NOT NULL,
            direction TEXT NOT NULL,
            payload_enc BLOB NOT NULL,
            status TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            read_at INTEGER,
            envelope TEXT,
            envelope_kind TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_messages_peer_created ON messages (peer_id, created_at, local_id);
        CREATE TABLE IF NOT EXISTS olm_account (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            pickle_enc BLOB NOT NULL,
            identity_key TEXT NOT NULL,
            signing_key TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS olm_sessions (
            peer_id TEXT PRIMARY KEY,
            pickle_enc BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS drafts (
            peer_id TEXT PRIMARY KEY,
            text_enc BLOB NOT NULL,
            updated_at INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS groups (
            group_id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            owner_id TEXT NOT NULL,
            created_at INTEGER NOT NULL DEFAULT 0,
            updated_at INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS group_members (
            group_id TEXT NOT NULL,
            user_id TEXT NOT NULL,
            username TEXT NOT NULL DEFAULT '',
            display_name TEXT NOT NULL DEFAULT '',
            avatar TEXT,
            signature TEXT,
            online INTEGER NOT NULL DEFAULT 0,
            ord INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (group_id, user_id)
        );
        CREATE TABLE IF NOT EXISTS identity_keys (
            user_id TEXT PRIMARY KEY,
            identity_key TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS conversation_prefs (
            peer_id TEXT PRIMARY KEY,
            pinned INTEGER NOT NULL DEFAULT 0,
            muted INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS contact_tags (
            user_id TEXT NOT NULL,
            tag TEXT NOT NULL,
            PRIMARY KEY (user_id, tag)
        );
        CREATE TABLE IF NOT EXISTS favorites (
            client_msg_id TEXT PRIMARY KEY,
            peer_id TEXT NOT NULL,
            sender_id TEXT,
            direction TEXT NOT NULL,
            payload_enc BLOB NOT NULL,
            created_at INTEGER NOT NULL,
            favorited_at INTEGER NOT NULL
        );
        INSERT OR IGNORE INTO identity_keys (user_id, identity_key)
            SELECT user_id, identity_key FROM contacts
            WHERE identity_key IS NOT NULL AND identity_key != '';
        """)
        try ensureColumn("messages", "envelope", "TEXT")
        try ensureColumn("messages", "envelope_kind", "TEXT")
        try ensureColumn("messages", "sender_id", "TEXT")
        try ensureColumn("contacts", "remark", "TEXT")
        try migratePlaintextDrafts()
    }

    private func ensureColumn(_ table: String, _ column: String, _ definition: String) throws {
        let statement = try prepare("PRAGMA table_info(\(table))")
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            if columnText(statement, 1) == column { return }
        }
        try exec("ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
    }

    /// 旧库里的明文草稿表直接丢弃重建，不留明文
    private func migratePlaintextDrafts() throws {
        let statement = try prepare("PRAGMA table_info(drafts)")
        var legacy = false
        while sqlite3_step(statement) == SQLITE_ROW {
            if columnText(statement, 1) == "text" { legacy = true }
        }
        sqlite3_finalize(statement)
        if legacy {
            try exec("""
            DROP TABLE drafts;
            CREATE TABLE drafts (peer_id TEXT PRIMARY KEY, text_enc BLOB NOT NULL, updated_at INTEGER NOT NULL DEFAULT 0);
            """)
        }
    }

    // MARK: - Low-level helpers

    private func exec(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "sqlite exec failed"
            sqlite3_free(error)
            throw DatabaseError(message: message)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError(message: String(cString: sqlite3_errmsg(handle)))
        }
        return statement
    }

    private func stepDone(_ statement: OpaquePointer) throws {
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError(message: String(cString: sqlite3_errmsg(handle)))
        }
    }

    private func bindText(_ statement: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(statement, index, value, -1, SQLITE_TRANSIENT)
    }

    private func bindOptText(_ statement: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(statement, index, value, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private func bindInt(_ statement: OpaquePointer, _ index: Int32, _ value: Int64) {
        sqlite3_bind_int64(statement, index, value)
    }

    private func bindOptInt(_ statement: OpaquePointer, _ index: Int32, _ value: Int64?) {
        if let value {
            sqlite3_bind_int64(statement, index, value)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private func bindBlob(_ statement: OpaquePointer, _ index: Int32, _ value: Data) {
        _ = value.withUnsafeBytes { buffer in
            sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(value.count), SQLITE_TRANSIENT)
        }
    }

    private func columnText(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard let text = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: text)
    }

    private func columnBlob(_ statement: OpaquePointer, _ index: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(statement, index) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, index)))
    }

    private func columnOptInt(_ statement: OpaquePointer, _ index: Int32) -> Int64? {
        sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, index)
    }

    private func encrypt(_ data: Data) throws -> Data {
        try AESGCMBox.seal(data, key: key)
    }

    private func decrypt(_ blob: Data) throws -> Data {
        try AESGCMBox.open(blob, key: key)
    }

    private func encryptJSON(_ value: JSONValue) throws -> Data {
        try encrypt(JSONEncoder().encode(value))
    }

    private func decryptJSON(_ blob: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: decrypt(blob))
    }

    // MARK: - Account & sessions

    public func loadAccount() throws -> StoredAccount? {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("SELECT identity_key, signing_key, pickle_enc FROM olm_account WHERE id = 1")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let blob = columnBlob(statement, 2) else { return nil }
        return StoredAccount(
            identityKey: columnText(statement, 0) ?? "",
            signingKey: columnText(statement, 1) ?? "",
            pickle: try decryptJSON(blob)
        )
    }

    public func saveAccount(_ account: StoredAccount) throws {
        lock.lock()
        defer { lock.unlock() }
        let blob = try encryptJSON(account.pickle)
        let statement = try prepare("""
        INSERT INTO olm_account (id, pickle_enc, identity_key, signing_key)
        VALUES (1, ?1, ?2, ?3)
        ON CONFLICT(id) DO UPDATE SET
            pickle_enc = excluded.pickle_enc,
            identity_key = excluded.identity_key,
            signing_key = excluded.signing_key
        """)
        defer { sqlite3_finalize(statement) }
        bindBlob(statement, 1, blob)
        bindText(statement, 2, account.identityKey)
        bindText(statement, 3, account.signingKey)
        try stepDone(statement)
    }

    public func loadSession(peerId: String) throws -> JSONValue? {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("SELECT pickle_enc FROM olm_sessions WHERE peer_id = ?1")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, peerId)
        guard sqlite3_step(statement) == SQLITE_ROW, let blob = columnBlob(statement, 0) else { return nil }
        return try decryptJSON(blob)
    }

    public func saveSession(peerId: String, pickle: JSONValue) throws {
        lock.lock()
        defer { lock.unlock() }
        let blob = try encryptJSON(pickle)
        let statement = try prepare("""
        INSERT INTO olm_sessions (peer_id, pickle_enc) VALUES (?1, ?2)
        ON CONFLICT(peer_id) DO UPDATE SET pickle_enc = excluded.pickle_enc
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, peerId)
        bindBlob(statement, 2, blob)
        try stepDone(statement)
    }

    public func deleteSession(peerId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("DELETE FROM olm_sessions WHERE peer_id = ?1")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, peerId)
        try stepDone(statement)
    }

    // MARK: - Contacts

    public func upsertContact(_ user: UserPublic, identityKey: String? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("""
        INSERT INTO contacts (user_id, username, display_name, avatar, signature, online, identity_key, updated_at)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
        ON CONFLICT(user_id) DO UPDATE SET
            username = excluded.username,
            display_name = excluded.display_name,
            avatar = excluded.avatar,
            signature = excluded.signature,
            online = excluded.online,
            identity_key = COALESCE(excluded.identity_key, contacts.identity_key),
            updated_at = excluded.updated_at
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, user.id)
        bindText(statement, 2, user.username)
        bindText(statement, 3, user.displayName)
        bindOptText(statement, 4, user.avatar)
        bindOptText(statement, 5, user.signature)
        bindInt(statement, 6, user.online ? 1 : 0)
        bindOptText(statement, 7, identityKey)
        bindInt(statement, 8, nowMillis())
        try stepDone(statement)
    }

    public func contacts() throws -> [UserPublic] {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("""
        SELECT user_id, username, display_name, avatar, signature, online FROM contacts
        ORDER BY COALESCE(NULLIF(remark, ''), display_name) COLLATE NOCASE, username COLLATE NOCASE
        """)
        defer { sqlite3_finalize(statement) }
        var result: [UserPublic] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            result.append(UserPublic(
                id: columnText(statement, 0) ?? "",
                username: columnText(statement, 1) ?? "",
                displayName: columnText(statement, 2) ?? "",
                avatar: columnText(statement, 3),
                signature: columnText(statement, 4),
                online: sqlite3_column_int64(statement, 5) != 0
            ))
        }
        return result
    }

    public func contact(userId: String) throws -> UserPublic? {
        try contacts().first { $0.id == userId }
    }

    public func setOnline(userId: String, online: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("UPDATE contacts SET online = ?2, updated_at = ?3 WHERE user_id = ?1")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, userId)
        bindInt(statement, 2, online ? 1 : 0)
        bindInt(statement, 3, nowMillis())
        try stepDone(statement)
    }

    /// 身份密钥单独存表：同群成员不是联系人也需要 TOFU 校验，不能往 contacts 插空白行
    public func setContactIdentityKey(userId: String, identityKey: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("""
        INSERT INTO identity_keys (user_id, identity_key) VALUES (?1, ?2)
        ON CONFLICT(user_id) DO UPDATE SET identity_key = excluded.identity_key
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, userId)
        bindText(statement, 2, identityKey)
        try stepDone(statement)
    }

    public func contactIdentityKey(userId: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("SELECT identity_key FROM identity_keys WHERE user_id = ?1")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, userId)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return columnText(statement, 0)
    }

    public func removeContact(userId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        for sql in ["DELETE FROM contacts WHERE user_id = ?1", "DELETE FROM contact_tags WHERE user_id = ?1"] {
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            bindText(statement, 1, userId)
            try stepDone(statement)
        }
    }

    /// 备注名只存本机（upsertContact 的 ON CONFLICT 不碰 remark 列）；NULL 即无备注
    public func setContactRemark(userId: String, remark: String?) throws {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("UPDATE contacts SET remark = ?2, updated_at = ?3 WHERE user_id = ?1")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, userId)
        bindOptText(statement, 2, remark)
        bindInt(statement, 3, nowMillis())
        try stepDone(statement)
    }

    public func contactRemarks() throws -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("SELECT user_id, remark FROM contacts WHERE remark IS NOT NULL AND remark != ''")
        defer { sqlite3_finalize(statement) }
        var result: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            if let id = columnText(statement, 0), let remark = columnText(statement, 1) {
                result[id] = remark
            }
        }
        return result
    }

    // MARK: - Contact tags

    /// 联系人标签（只存本机）：user_id → 标签数组，按名称排序
    public func contactTags() throws -> [String: [String]] {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("SELECT user_id, tag FROM contact_tags ORDER BY user_id, tag")
        defer { sqlite3_finalize(statement) }
        var result: [String: [String]] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let userId = columnText(statement, 0), let tag = columnText(statement, 1) else { continue }
            result[userId, default: []].append(tag)
        }
        return result
    }

    /// 整组覆盖某个联系人的标签
    public func setContactTags(userId: String, tags: [String]) throws {
        lock.lock()
        defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do {
            let del = try prepare("DELETE FROM contact_tags WHERE user_id = ?1")
            bindText(del, 1, userId)
            try stepDone(del)
            sqlite3_finalize(del)
            for tag in Set(tags) {
                let ins = try prepare("INSERT OR IGNORE INTO contact_tags (user_id, tag) VALUES (?1, ?2)")
                bindText(ins, 1, userId)
                bindText(ins, 2, tag)
                try stepDone(ins)
                sqlite3_finalize(ins)
            }
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    /// 重命名标签；同一联系人已带目标标签时合并去重
    public func renameTag(from old: String, to new: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do {
            let copy = try prepare("INSERT OR IGNORE INTO contact_tags (user_id, tag) SELECT user_id, ?2 FROM contact_tags WHERE tag = ?1")
            bindText(copy, 1, old)
            bindText(copy, 2, new)
            try stepDone(copy)
            sqlite3_finalize(copy)
            let del = try prepare("DELETE FROM contact_tags WHERE tag = ?1")
            bindText(del, 1, old)
            try stepDone(del)
            sqlite3_finalize(del)
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    public func deleteTag(_ tag: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("DELETE FROM contact_tags WHERE tag = ?1")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, tag)
        try stepDone(statement)
    }

    // MARK: - Messages

    /// 单行解密失败只把该行降级为「无法解密」，不拖垮整个会话列表
    private func messageFromRow(_ statement: OpaquePointer) -> StoredMessage {
        let payload: MessagePayload
        if let blob = columnBlob(statement, 5),
           let data = try? decrypt(blob),
           let decoded = try? EchoJSON.decoder.decode(MessagePayload.self, from: data) {
            payload = decoded
        } else {
            payload = .undecryptable
        }
        return StoredMessage(
            localId: sqlite3_column_int64(statement, 0),
            clientMsgId: columnText(statement, 1) ?? "",
            serverId: columnOptInt(statement, 2),
            peerId: columnText(statement, 3) ?? "",
            senderId: columnText(statement, 11),
            direction: StoredMessage.Direction(rawValue: columnText(statement, 4) ?? "in") ?? .incoming,
            payload: payload,
            status: StoredMessage.Status(rawValue: columnText(statement, 6) ?? "received") ?? .received,
            createdAt: sqlite3_column_int64(statement, 7),
            readAt: columnOptInt(statement, 8),
            envelope: columnText(statement, 9),
            envelopeKind: columnText(statement, 10)
        )
    }

    /// 以 client_msg_id 幂等：重复写入只更新信封与状态
    @discardableResult
    public func insertMessage(_ message: StoredMessage) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        let blob = try encrypt(EchoJSON.encoder.encode(message.payload))
        let statement = try prepare("""
        INSERT INTO messages (client_msg_id, server_id, peer_id, direction, payload_enc, status, created_at, read_at, envelope, envelope_kind, sender_id)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
        ON CONFLICT(client_msg_id) DO UPDATE SET
            server_id = COALESCE(excluded.server_id, messages.server_id),
            payload_enc = excluded.payload_enc,
            status = excluded.status,
            created_at = excluded.created_at,
            read_at = COALESCE(excluded.read_at, messages.read_at),
            envelope = COALESCE(excluded.envelope, messages.envelope),
            envelope_kind = COALESCE(excluded.envelope_kind, messages.envelope_kind),
            sender_id = COALESCE(excluded.sender_id, messages.sender_id)
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, message.clientMsgId)
        bindOptInt(statement, 2, message.serverId)
        bindText(statement, 3, message.peerId)
        bindText(statement, 4, message.direction.rawValue)
        bindBlob(statement, 5, blob)
        bindText(statement, 6, message.status.rawValue)
        bindInt(statement, 7, message.createdAt)
        bindOptInt(statement, 8, message.readAt)
        bindOptText(statement, 9, message.envelope)
        bindOptText(statement, 10, message.envelopeKind)
        bindOptText(statement, 11, message.senderId)
        try stepDone(statement)

        let lookup = try prepare("SELECT local_id FROM messages WHERE client_msg_id = ?1")
        defer { sqlite3_finalize(lookup) }
        bindText(lookup, 1, message.clientMsgId)
        guard sqlite3_step(lookup) == SQLITE_ROW else {
            throw DatabaseError(message: "inserted message vanished")
        }
        return sqlite3_column_int64(lookup, 0)
    }

    public func updateMessage(clientMsgId: String, status: StoredMessage.Status, serverId: Int64?, createdAt: Int64?) throws {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("""
        UPDATE messages SET
            status = ?2,
            server_id = COALESCE(?3, server_id),
            created_at = COALESCE(?4, created_at)
        WHERE client_msg_id = ?1
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, clientMsgId)
        bindText(statement, 2, status.rawValue)
        bindOptInt(statement, 3, serverId)
        bindOptInt(statement, 4, createdAt)
        try stepDone(statement)
    }

    public func message(clientMsgId: String) throws -> StoredMessage? {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("SELECT \(Self.messageColumns) FROM messages WHERE client_msg_id = ?1")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, clientMsgId)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return messageFromRow(statement)
    }

    public func messageExists(clientMsgId: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("SELECT 1 FROM messages WHERE client_msg_id = ?1 LIMIT 1")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, clientMsgId)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    public func messageExists(serverId: Int64) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("SELECT 1 FROM messages WHERE server_id = ?1 LIMIT 1")
        defer { sqlite3_finalize(statement) }
        bindInt(statement, 1, serverId)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    public func messages(peerId: String) throws -> [StoredMessage] {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("""
        SELECT \(Self.messageColumns) FROM messages
        WHERE peer_id = ?1 ORDER BY created_at ASC, local_id ASC
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, peerId)
        var result: [StoredMessage] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            result.append(messageFromRow(statement))
        }
        return result
    }

    /// 待发送的出站消息（含断线排队与崩溃残留），重连后按写入顺序重发
    public func pendingOutgoingMessages() throws -> [StoredMessage] {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("""
        SELECT \(Self.messageColumns) FROM messages
        WHERE direction = 'out' AND status = 'pending' ORDER BY created_at ASC, local_id ASC
        """)
        defer { sqlite3_finalize(statement) }
        var result: [StoredMessage] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            result.append(messageFromRow(statement))
        }
        return result
    }

    /// 在解密后的文本与文件名里做大小写不敏感匹配，按时间倒序返回。
    public func searchMessages(query: String, limit: Int = 50) throws -> [StoredMessage] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("""
        SELECT \(Self.messageColumns) FROM messages ORDER BY created_at DESC, local_id DESC
        """)
        defer { sqlite3_finalize(statement) }
        var result: [StoredMessage] = []
        while result.count < limit, sqlite3_step(statement) == SQLITE_ROW {
            let message = messageFromRow(statement)
            let matchesText = message.payload.text?.localizedCaseInsensitiveContains(needle) == true
            let matchesFile = message.payload.file?.name.localizedCaseInsensitiveContains(needle) == true
            if matchesText || matchesFile {
                result.append(message)
            }
        }
        return result
    }

    public func unreadCount(peerId: String) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        return try unreadCountLocked(peerId: peerId)
    }

    private func unreadCountLocked(peerId: String) throws -> Int {
        let statement = try prepare("""
        SELECT COUNT(*) FROM messages WHERE peer_id = ?1 AND direction = 'in' AND read_at IS NULL
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, peerId)
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(statement, 0))
    }

    public func unreadMaxServerId(peerId: String) throws -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("""
        SELECT MAX(server_id) FROM messages
        WHERE peer_id = ?1 AND direction = 'in' AND read_at IS NULL AND server_id IS NOT NULL
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, peerId)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return columnOptInt(statement, 0)
    }

    @discardableResult
    public func markIncomingRead(peerId: String, upToServerId: Int64, now: Int64) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("""
        UPDATE messages SET read_at = ?3
        WHERE peer_id = ?1 AND direction = 'in' AND server_id IS NOT NULL AND server_id <= ?2 AND read_at IS NULL
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, peerId)
        bindInt(statement, 2, upToServerId)
        bindInt(statement, 3, now)
        try stepDone(statement)
        return Int(sqlite3_changes(handle))
    }

    public func markOutgoingRead(peerId: String, upToServerId: Int64, now: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("""
        UPDATE messages SET read_at = ?3
        WHERE peer_id = ?1 AND direction = 'out' AND server_id IS NOT NULL AND server_id <= ?2 AND read_at IS NULL
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, peerId)
        bindInt(statement, 2, upToServerId)
        bindInt(statement, 3, now)
        try stepDone(statement)
    }

    public func maxServerId() throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("SELECT COALESCE(MAX(server_id), 0) FROM messages")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return sqlite3_column_int64(statement, 0)
    }

    /// 入站同步游标独立于本地已见最大 server_id：自己发出的消息 id 更大时不能跳过对方更小的入站消息
    public func syncCursor() throws -> Int64 {
        Int64(try setting("sync_cursor") ?? "0") ?? 0
    }

    public func setSyncCursor(_ cursor: Int64) throws {
        try setSetting("sync_cursor", String(cursor))
    }

    public func setOutgoingEnvelope(clientMsgId: String, envelope: String, envelopeKind: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("""
        UPDATE messages SET envelope = ?2, envelope_kind = ?3 WHERE client_msg_id = ?1
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, clientMsgId)
        bindText(statement, 2, envelope)
        bindText(statement, 3, envelopeKind)
        try stepDone(statement)
    }

    private func lastMessageLocked(peerId: String) throws -> StoredMessage? {
        let statement = try prepare("""
        SELECT \(Self.messageColumns) FROM messages
        WHERE peer_id = ?1 ORDER BY created_at DESC, local_id DESC LIMIT 1
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, peerId)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return messageFromRow(statement)
    }

    public func conversationSummaries() throws -> [ConversationSummary] {
        lock.lock()
        defer { lock.unlock() }
        let peersStatement = try prepare("""
        SELECT peer_id, MAX(created_at) AS latest FROM messages GROUP BY peer_id ORDER BY latest DESC
        """)
        defer { sqlite3_finalize(peersStatement) }
        var peers: [(String, Int64)] = []
        while sqlite3_step(peersStatement) == SQLITE_ROW {
            peers.append((columnText(peersStatement, 0) ?? "", sqlite3_column_int64(peersStatement, 1)))
        }
        var result: [ConversationSummary] = []
        for (peer, latest) in peers {
            result.append(ConversationSummary(
                peerId: peer,
                lastMessage: try lastMessageLocked(peerId: peer),
                lastActivityAt: latest,
                unreadCount: try unreadCountLocked(peerId: peer)
            ))
        }
        return result
    }

    // MARK: - Groups

    /// 群与成员整组覆盖写；成员按服务端返回顺序落 ord
    public func upsertGroup(_ group: GroupDto) throws {
        lock.lock()
        defer { lock.unlock() }
        try upsertGroupLocked(group)
    }

    private func upsertGroupLocked(_ group: GroupDto) throws {
        let statement = try prepare("""
        INSERT INTO groups (group_id, name, owner_id, created_at, updated_at)
        VALUES (?1, ?2, ?3, ?4, ?5)
        ON CONFLICT(group_id) DO UPDATE SET
            name = excluded.name,
            owner_id = excluded.owner_id,
            updated_at = excluded.updated_at
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, group.id)
        bindText(statement, 2, group.name)
        bindText(statement, 3, group.ownerId)
        bindInt(statement, 4, group.createdAt)
        bindInt(statement, 5, group.updatedAt)
        try stepDone(statement)

        let clear = try prepare("DELETE FROM group_members WHERE group_id = ?1")
        defer { sqlite3_finalize(clear) }
        bindText(clear, 1, group.id)
        try stepDone(clear)

        for (index, member) in group.members.enumerated() {
            try insertGroupMemberLocked(groupId: group.id, member: member, ord: Int64(index))
        }
    }

    private func insertGroupMemberLocked(groupId: String, member: UserPublic, ord: Int64) throws {
        let statement = try prepare("""
        INSERT INTO group_members (group_id, user_id, username, display_name, avatar, signature, online, ord)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
        ON CONFLICT(group_id, user_id) DO UPDATE SET
            username = excluded.username,
            display_name = excluded.display_name,
            avatar = excluded.avatar,
            signature = excluded.signature,
            online = excluded.online,
            ord = excluded.ord
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, groupId)
        bindText(statement, 2, member.id)
        bindText(statement, 3, member.username)
        bindText(statement, 4, member.displayName)
        bindOptText(statement, 5, member.avatar)
        bindOptText(statement, 6, member.signature)
        bindInt(statement, 7, member.online ? 1 : 0)
        bindInt(statement, 8, ord)
        try stepDone(statement)
    }

    public func groups() throws -> [GroupDto] {
        lock.lock()
        defer { lock.unlock() }
        return try groupsLocked()
    }

    private func groupsLocked() throws -> [GroupDto] {
        let statement = try prepare("""
        SELECT group_id, name, owner_id, created_at, updated_at FROM groups
        ORDER BY updated_at DESC, group_id ASC
        """)
        defer { sqlite3_finalize(statement) }
        var rows: [(id: String, name: String, ownerId: String, createdAt: Int64, updatedAt: Int64)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((
                columnText(statement, 0) ?? "",
                columnText(statement, 1) ?? "",
                columnText(statement, 2) ?? "",
                sqlite3_column_int64(statement, 3),
                sqlite3_column_int64(statement, 4)
            ))
        }
        return try rows.map { row in
            GroupDto(
                id: row.id,
                name: row.name,
                ownerId: row.ownerId,
                members: try groupMembersLocked(groupId: row.id),
                createdAt: row.createdAt,
                updatedAt: row.updatedAt
            )
        }
    }

    private func groupMembersLocked(groupId: String) throws -> [UserPublic] {
        let statement = try prepare("""
        SELECT user_id, username, display_name, avatar, signature, online FROM group_members
        WHERE group_id = ?1 ORDER BY ord ASC, user_id ASC
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, groupId)
        var members: [UserPublic] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            members.append(UserPublic(
                id: columnText(statement, 0) ?? "",
                username: columnText(statement, 1) ?? "",
                displayName: columnText(statement, 2) ?? "",
                avatar: columnText(statement, 3),
                signature: columnText(statement, 4),
                online: sqlite3_column_int64(statement, 5) != 0
            ))
        }
        return members
    }

    public func group(id: String) throws -> GroupDto? {
        lock.lock()
        defer { lock.unlock() }
        return try groupLocked(id: id)
    }

    private func groupLocked(id: String) throws -> GroupDto? {
        let statement = try prepare("SELECT group_id, name, owner_id, created_at, updated_at FROM groups WHERE group_id = ?1")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, id)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return GroupDto(
            id: columnText(statement, 0) ?? "",
            name: columnText(statement, 1) ?? "",
            ownerId: columnText(statement, 2) ?? "",
            members: try groupMembersLocked(groupId: id),
            createdAt: sqlite3_column_int64(statement, 3),
            updatedAt: sqlite3_column_int64(statement, 4)
        )
    }

    /// 删群连同本地聊天记录与草稿（退群/被移出后不再显示该会话）
    public func deleteGroup(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try deleteGroupLocked(id: id)
    }

    private func deleteGroupLocked(id: String) throws {
        for sql in [
            "DELETE FROM group_members WHERE group_id = ?1",
            "DELETE FROM groups WHERE group_id = ?1",
            "DELETE FROM messages WHERE peer_id = ?1",
            "DELETE FROM drafts WHERE peer_id = ?1",
            "DELETE FROM conversation_prefs WHERE peer_id = ?1",
        ] {
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            bindText(statement, 1, id)
            try stepDone(statement)
        }
    }

    /// 以服务端列表为准：upsert 全部，并把已退出/被移出的群连同消息清掉
    public func syncGroups(_ groups: [GroupDto]) throws {
        lock.lock()
        defer { lock.unlock() }
        let keep = Set(groups.map(\.id))
        var stale: [String] = []
        let statement = try prepare("SELECT group_id FROM groups")
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            if let id = columnText(statement, 0), !keep.contains(id) {
                stale.append(id)
            }
        }
        for id in stale {
            try deleteGroupLocked(id: id)
        }
        for group in groups {
            try upsertGroupLocked(group)
        }
    }

    // MARK: - Settings & drafts

    public func setting(_ key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("SELECT value FROM settings WHERE key = ?1")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, key)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return columnText(statement, 0)
    }

    public func setSetting(_ key: String, _ value: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("""
        INSERT INTO settings (key, value) VALUES (?1, ?2)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, key)
        bindText(statement, 2, value)
        try stepDone(statement)
    }

    public func draft(peerId: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("SELECT text_enc FROM drafts WHERE peer_id = ?1")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, peerId)
        guard sqlite3_step(statement) == SQLITE_ROW, let blob = columnBlob(statement, 0) else { return nil }
        return String(data: try decrypt(blob), encoding: .utf8)
    }

    /// 全部草稿（peer_id → 明文），解密失败的坏行跳过
    public func allDrafts() throws -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("SELECT peer_id, text_enc FROM drafts")
        defer { sqlite3_finalize(statement) }
        var result: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let peerId = columnText(statement, 0),
                  let blob = columnBlob(statement, 1),
                  let data = try? decrypt(blob),
                  let text = String(data: data, encoding: .utf8) else { continue }
            result[peerId] = text
        }
        return result
    }

    public func setDraft(peerId: String, text: String?) throws {
        lock.lock()
        defer { lock.unlock() }
        if let text {
            let blob = try encrypt(Data(text.utf8))
            let statement = try prepare("""
            INSERT INTO drafts (peer_id, text_enc, updated_at) VALUES (?1, ?2, ?3)
            ON CONFLICT(peer_id) DO UPDATE SET text_enc = excluded.text_enc, updated_at = excluded.updated_at
            """)
            defer { sqlite3_finalize(statement) }
            bindText(statement, 1, peerId)
            bindBlob(statement, 2, blob)
            bindInt(statement, 3, nowMillis())
            try stepDone(statement)
        } else {
            let statement = try prepare("DELETE FROM drafts WHERE peer_id = ?1")
            defer { sqlite3_finalize(statement) }
            bindText(statement, 1, peerId)
            try stepDone(statement)
        }
    }

    // MARK: - Conversation prefs

    public func conversationPrefs() throws -> ConversationPrefs {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("SELECT peer_id, pinned, muted FROM conversation_prefs")
        defer { sqlite3_finalize(statement) }
        var prefs = ConversationPrefs()
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let peerId = columnText(statement, 0) else { continue }
            if sqlite3_column_int64(statement, 1) != 0 { prefs.pinned.insert(peerId) }
            if sqlite3_column_int64(statement, 2) != 0 { prefs.muted.insert(peerId) }
        }
        return prefs
    }

    public func setPinned(peerId: String, _ pinned: Bool) throws {
        try updateConversationPref(peerId: peerId, column: "pinned", value: pinned)
    }

    public func setMuted(peerId: String, _ muted: Bool) throws {
        try updateConversationPref(peerId: peerId, column: "muted", value: muted)
    }

    private func updateConversationPref(peerId: String, column: String, value: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        let other = column == "pinned" ? "muted" : "pinned"
        let upsert = try prepare("""
        INSERT INTO conversation_prefs (peer_id, \(column), \(other)) VALUES (?1, ?2, 0)
        ON CONFLICT(peer_id) DO UPDATE SET \(column) = excluded.\(column)
        """)
        defer { sqlite3_finalize(upsert) }
        bindText(upsert, 1, peerId)
        bindInt(upsert, 2, value ? 1 : 0)
        try stepDone(upsert)
        let prune = try prepare("DELETE FROM conversation_prefs WHERE peer_id = ?1 AND pinned = 0 AND muted = 0")
        defer { sqlite3_finalize(prune) }
        bindText(prune, 1, peerId)
        try stepDone(prune)
    }

    // MARK: - Favorites

    public func addFavorite(_ message: StoredMessage) throws {
        lock.lock()
        defer { lock.unlock() }
        let favoritedAt = nowMillis()
        let blob = try encrypt(EchoJSON.encoder.encode(message.payload))
        let statement = try prepare("""
        INSERT INTO favorites (client_msg_id, peer_id, sender_id, direction, payload_enc, created_at, favorited_at)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
        ON CONFLICT(client_msg_id) DO UPDATE SET payload_enc = excluded.payload_enc
        """)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, message.clientMsgId)
        bindText(statement, 2, message.peerId)
        bindOptText(statement, 3, message.senderId)
        bindText(statement, 4, message.direction.rawValue)
        bindBlob(statement, 5, blob)
        bindInt(statement, 6, message.createdAt)
        bindInt(statement, 7, favoritedAt)
        try stepDone(statement)
    }

    public func removeFavorite(clientMsgId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("DELETE FROM favorites WHERE client_msg_id = ?1")
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, clientMsgId)
        try stepDone(statement)
    }

    public func favorites() throws -> [FavoriteItem] {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare("""
        SELECT client_msg_id, peer_id, sender_id, direction, payload_enc, created_at, favorited_at
        FROM favorites ORDER BY favorited_at DESC, client_msg_id
        """)
        defer { sqlite3_finalize(statement) }
        var result: [FavoriteItem] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let clientMsgId = columnText(statement, 0),
                  let peerId = columnText(statement, 1),
                  let blob = columnBlob(statement, 4),
                  let data = try? decrypt(blob),
                  let payload = try? EchoJSON.decoder.decode(MessagePayload.self, from: data) else { continue }
            result.append(FavoriteItem(
                clientMsgId: clientMsgId,
                peerId: peerId,
                senderId: columnText(statement, 2),
                direction: StoredMessage.Direction(rawValue: columnText(statement, 3) ?? "in") ?? .incoming,
                payload: payload,
                createdAt: sqlite3_column_int64(statement, 5),
                favoritedAt: sqlite3_column_int64(statement, 6)
            ))
        }
        return result
    }

    /// 登出/凭据失效时清掉账号数据，保留 Olm 身份与设置：同设备重登不换安全码
    public func clearUserData() throws {
        lock.lock()
        defer { lock.unlock() }
        try exec("""
        DELETE FROM messages;
        DELETE FROM olm_sessions;
        DELETE FROM contacts;
        DELETE FROM drafts;
        DELETE FROM groups;
        DELETE FROM group_members;
        DELETE FROM identity_keys;
        DELETE FROM conversation_prefs;
        DELETE FROM contact_tags;
        DELETE FROM favorites;
        DELETE FROM settings WHERE key = 'sync_cursor';
        """)
    }

    /// 换账号或彻底重置时连身份与会话配置一起清除
    public func wipe() throws {
        lock.lock()
        defer { lock.unlock() }
        try exec("""
        DELETE FROM messages;
        DELETE FROM olm_sessions;
        DELETE FROM olm_account;
        DELETE FROM contacts;
        DELETE FROM drafts;
        DELETE FROM groups;
        DELETE FROM group_members;
        DELETE FROM identity_keys;
        DELETE FROM conversation_prefs;
        DELETE FROM contact_tags;
        DELETE FROM favorites;
        DELETE FROM settings;
        """)
    }
}
