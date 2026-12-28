import Foundation
import Observation
import UniformTypeIdentifiers

public enum EngineError: Error, LocalizedError, Equatable {
    case notAuthenticated
    case notConnected
    case noSession
    case messageNotFound
    case missingIdentityKey
    case attachmentTooLarge
    case insecureServerURL

    public var errorDescription: String? {
        switch self {
        case .notAuthenticated: return "尚未登录"
        case .notConnected: return "未连接到服务器"
        case .noSession: return "缺少加密会话"
        case .messageNotFound: return "找不到该消息"
        case .missingIdentityKey: return "尚未获取到对方的安全码"
        case .attachmentTooLarge: return "文件超过 25 MB 上限"
        case .insecureServerURL: return "远程服务器必须使用 https://"
        }
    }
}

/// 客户端核心：认证、连接状态机、密钥发布、E2EE 收发、同步、未读、联系人。
@MainActor
@Observable
public final class ChatEngine {
    public enum Phase: Equatable, Sendable {
        case loggedOut
        case connecting
        case synced
        case reconnecting
    }

    public struct Config: Sendable {
        public var serverURL: URL
        public var dataDir: URL
        public var keychainService: String
        public var keychainUseSecurity: Bool
        public var autoReconnect: Bool

        public init(
            serverURL: URL = URL(string: "http://127.0.0.1:4000")!,
            dataDir: URL,
            keychainService: String = "studio.echo.app",
            keychainUseSecurity: Bool = true,
            autoReconnect: Bool = true
        ) {
            self.serverURL = serverURL
            self.dataDir = dataDir
            self.keychainService = keychainService
            self.keychainUseSecurity = keychainUseSecurity
            self.autoReconnect = autoReconnect
        }

        /// 本机回环允许 http（ws），其余地址必须 https（wss 由其推导）。
        public static func isAllowedServerURL(_ url: URL) -> Bool {
            guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return false }
            if scheme == "https" { return true }
            return scheme == "http" && (host == "127.0.0.1" || host == "localhost" || host == "::1")
        }
    }

    public private(set) var phase: Phase = .loggedOut
    public private(set) var me: UserPublic?
    public private(set) var contacts: [UserPublic] = []
    public private(set) var conversations: [ConversationSummary] = []
    public private(set) var messagesByPeer: [String: [StoredMessage]] = [:]
    public private(set) var typingPeers: Set<String> = []
    /// peerId → 提示文案（TOFU 身份码变更等）
    public private(set) var identityWarnings: [String: String] = [:]
    public private(set) var blockedUserIds: Set<String> = []
    public private(set) var lastError: String?
    public var activePeerID: String?
    /// 入站新消息落库后回调（本地通知用）
    @ObservationIgnored public var onIncomingMessage: ((StoredMessage) -> Void)?

    @ObservationIgnored private let config: Config
    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private let crypto = CryptoService()
    @ObservationIgnored private let keychain: KeychainStore
    @ObservationIgnored private let db: EchoDB
    @ObservationIgnored private let cacheKey: Data
    @ObservationIgnored private var ws: WSClient?
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var account: StoredAccount?
    @ObservationIgnored private var reconnectAttempt = 0
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?

    public init(config: Config) throws {
        guard Config.isAllowedServerURL(config.serverURL) else { throw EngineError.insecureServerURL }
        self.config = config
        self.api = APIClient(baseURL: config.serverURL)
        self.keychain = KeychainStore(
            service: config.keychainService,
            fallbackURL: config.dataDir.appendingPathComponent("master.key"),
            useSecurityFramework: config.keychainUseSecurity
        )
        try FileManager.default.createDirectory(
            at: config.dataDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let masterKey = try keychain.loadOrCreateMasterKey()
        self.cacheKey = masterKey
        let dbURL = config.dataDir.appendingPathComponent("echo.sqlite")
        self.db = try EchoDB(path: dbURL.path, key: masterKey)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dbURL.path)
    }

    // MARK: - 认证

    public func register(username: String, password: String, displayName: String? = nil) async throws {
        let auth = try await api.register(username: username, password: password, displayName: displayName)
        try await completeAuth(auth)
    }

    public func login(username: String, password: String) async throws {
        let auth = try await api.login(username: username, password: password)
        try await completeAuth(auth)
    }

    /// 启动时恢复上次登录；无 token 或 token 失效返回 false。
    public func restoreSession() async -> Bool {
        guard let saved = keychain.loadToken() else { return false }
        token = saved
        do {
            try await connectAndSync()
            return true
        } catch {
            return false
        }
    }

    public func logout() async {
        if let token { await api.logout(token: token) }
        reconnectTask?.cancel()
        reconnectTask = nil
        await ws?.disconnect()
        ws = nil
        token = nil
        keychain.deleteToken()
        account = nil
        try? db.wipe()
        me = nil
        contacts = []
        conversations = []
        messagesByPeer = [:]
        typingPeers = []
        identityWarnings = [:]
        blockedUserIds = []
        clearAttachmentCache()
        activePeerID = nil
        lastError = nil
        phase = .loggedOut
    }

    private func completeAuth(_ auth: AuthResult) async throws {
        token = auth.token
        me = auth.user
        try? keychain.storeToken(auth.token)
        try await connectAndSync()
    }

    // MARK: - 连接与同步

    private func connectAndSync() async throws {
        guard let token else { throw EngineError.notAuthenticated }
        reconnectTask?.cancel()
        reconnectTask = nil
        await ws?.disconnect()
        phase = .connecting
        let client = WSClient(url: api.wsURL)
        await client.setHandlers(
            onEvent: { [weak self] frame in
                Task { @MainActor [weak self] in self?.handle(event: frame) }
            },
            onDisconnect: { [weak self] reason in
                Task { @MainActor [weak self] in self?.handleDisconnect(reason: reason) }
            }
        )
        ws = client
        do {
            await client.connect()
            let authData = try await client.request("auth", ["token": .string(token)])
            let authOk = try decode(AuthOkData.self, from: authData)
            me = authOk.user
            for contact in authOk.contacts {
                try db.upsertContact(contact)
            }
            let otkCount = try await publishKeys()
            try await syncAll()
            try? await refreshBlocks()
            if otkCount < 10 {
                try await replenishOneTimeKeys()
            }
            reconnectAttempt = 0
            lastError = nil
            phase = .synced
            refreshFromDB()
        } catch {
            lastError = error.localizedDescription
            if case WSClientError.server(let code, _) = error, code == "AUTH_INVALID" {
                self.token = nil
                self.me = nil
                keychain.deleteToken()
                phase = .loggedOut
                throw error
            }
            if config.autoReconnect, self.token != nil {
                scheduleReconnect()
            }
            throw error
        }
    }

    private func scheduleReconnect() {
        guard config.autoReconnect, token != nil, reconnectTask == nil else { return }
        phase = .reconnecting
        reconnectAttempt += 1
        // 1s → 2s → 4s … 封顶 30s
        let delay = min(30.0, pow(2.0, Double(reconnectAttempt - 1)))
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.reconnectTask = nil
            do {
                try await self.connectAndSync()
            } catch {
                // connectAndSync 内部已记录错误并再次调度
            }
        }
    }

    private func handleDisconnect(reason: String?) {
        guard token != nil, phase != .loggedOut else { return }
        if let reason, !reason.isEmpty { lastError = reason }
        if config.autoReconnect {
            scheduleReconnect()
        } else {
            phase = .reconnecting
        }
    }

    private func requireWS() throws -> WSClient {
        guard let ws else { throw EngineError.notConnected }
        return ws
    }

    private func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
        let data = try JSONEncoder().encode(value)
        return try EchoJSON.decoder.decode(type, from: data)
    }

    private func publishKeys() async throws -> Int {
        let isNew = try db.loadAccount() == nil
        let current = try loadOrCreateAccount()
        let generated = try crypto.generateOneTimeKeys(pickle: current.pickle, count: isNew ? 50 : 10)
        let updated = StoredAccount(identityKey: current.identityKey, signingKey: current.signingKey, pickle: generated.pickle)
        try db.saveAccount(updated)
        account = updated
        let reply = try await requireWS().request("keys.publish", [
            "identity_key": .string(updated.identityKey),
            "signing_key": .string(updated.signingKey),
            "one_time_keys": .array(generated.oneTimeKeys.map { JSONValue.string($0) }),
        ])
        return try decode(KeyPublishReply.self, from: reply).otkCount
    }

    /// 服务器剩余 OTK 低于阈值时补一批，避免别人发起会话时拿不到一次性密钥
    private func replenishOneTimeKeys() async throws {
        let current = try loadOrCreateAccount()
        let generated = try crypto.generateOneTimeKeys(pickle: current.pickle, count: 50)
        let updated = StoredAccount(identityKey: current.identityKey, signingKey: current.signingKey, pickle: generated.pickle)
        try db.saveAccount(updated)
        account = updated
        _ = try await requireWS().request("keys.publish", [
            "identity_key": .string(updated.identityKey),
            "signing_key": .string(updated.signingKey),
            "one_time_keys": .array(generated.oneTimeKeys.map { JSONValue.string($0) }),
        ])
    }

    private func loadOrCreateAccount() throws -> StoredAccount {
        if let account { return account }
        if let existing = try db.loadAccount() {
            account = existing
            return existing
        }
        let generated = try crypto.generateAccount()
        let created = StoredAccount(identityKey: generated.identityKey, signingKey: generated.signingKey, pickle: generated.pickle)
        try db.saveAccount(created)
        account = created
        return created
    }

    private func syncAll() async throws {
        let client = try requireWS()
        var afterId = try db.maxServerId()
        while true {
            let data = try await client.request("sync", [
                "after_id": .number(Double(afterId)),
                "limit": .number(200),
            ])
            let page = try decode(SyncReply.self, from: data)
            for dto in page.messages {
                try await processIncoming(dto: dto)
                afterId = max(afterId, dto.id)
            }
            if !page.hasMore { break }
        }
    }

    // MARK: - 入站解密

    private func processIncoming(dto: MessageDto) async throws {
        let clientMsgId = dto.clientMsgId ?? "srv-\(dto.id)"
        if try db.messageExists(clientMsgId: clientMsgId) { return }
        let peerId = dto.from
        let payload: MessagePayload
        do {
            if dto.envelopeKind == "prekey" {
                if let session = try db.loadSession(peerId: peerId),
                   let decrypted = try? crypto.decrypt(sessionPickle: session, envelope: dto.envelope) {
                    try db.saveSession(peerId: peerId, pickle: decrypted.sessionPickle)
                    payload = try decodePayload(decrypted.plaintext)
                } else {
                    let inbound = try await decryptInboundPrekey(peerId: peerId, envelope: dto.envelope)
                    let current = try loadOrCreateAccount()
                    let updated = StoredAccount(identityKey: current.identityKey, signingKey: current.signingKey, pickle: inbound.accountPickle)
                    try db.saveAccount(updated)
                    account = updated
                    try db.saveSession(peerId: peerId, pickle: inbound.sessionPickle)
                    payload = try decodePayload(inbound.plaintext)
                }
            } else {
                guard let session = try db.loadSession(peerId: peerId) else { throw EngineError.noSession }
                let decrypted = try crypto.decrypt(sessionPickle: session, envelope: dto.envelope)
                try db.saveSession(peerId: peerId, pickle: decrypted.sessionPickle)
                payload = try decodePayload(decrypted.plaintext)
            }
        } catch {
            payload = .undecryptable
        }
        let message = StoredMessage(
            clientMsgId: clientMsgId,
            serverId: dto.id,
            peerId: peerId,
            direction: .incoming,
            payload: payload,
            status: .received,
            createdAt: dto.createdAt,
            readAt: dto.readAt
        )
        try db.insertMessage(message)
        refreshFromDB()
        if let stored = try? db.message(clientMsgId: clientMsgId) {
            onIncomingMessage?(stored)
        }
        if activePeerID == peerId {
            await markRead(peerId: peerId)
        }
    }

    private func decryptInboundPrekey(
        peerId: String,
        envelope: String
    ) async throws -> (plaintext: String, sessionPickle: JSONValue, accountPickle: JSONValue) {
        if let stored = try db.contactIdentityKey(userId: peerId) {
            let current = try loadOrCreateAccount()
            do {
                let inbound = try crypto.createInbound(accountPickle: current.pickle, identityKey: stored, envelope: envelope)
                return (inbound.plaintext, inbound.sessionPickle, inbound.pickle)
            } catch {
                // 本地记录的身份码可能已过期（对方重装/换设备）：取最新 bundle 重试并告警
                let bundle = try await fetchBundle(peerId: peerId)
                let refreshed = try loadOrCreateAccount()
                let inbound = try crypto.createInbound(accountPickle: refreshed.pickle, identityKey: bundle.identityKey, envelope: envelope)
                return (inbound.plaintext, inbound.sessionPickle, inbound.pickle)
            }
        }
        let bundle = try await fetchBundle(peerId: peerId)
        let current = try loadOrCreateAccount()
        let inbound = try crypto.createInbound(accountPickle: current.pickle, identityKey: bundle.identityKey, envelope: envelope)
        return (inbound.plaintext, inbound.sessionPickle, inbound.pickle)
    }

    private func fetchBundle(peerId: String) async throws -> KeyBundle {
        let data = try await requireWS().request("keys.fetch", ["user_id": .string(peerId)])
        let bundle = try decode(KeyBundle.self, from: data)
        if let stored = try db.contactIdentityKey(userId: peerId), stored != bundle.identityKey {
            identityWarnings[peerId] = "对方的安全码已变更，请通过其他渠道核实"
            try db.deleteSession(peerId: peerId)
        }
        try db.setContactIdentityKey(userId: peerId, identityKey: bundle.identityKey)
        return bundle
    }

    private func decodePayload(_ plaintext: String) throws -> MessagePayload {
        try EchoJSON.decoder.decode(MessagePayload.self, from: Data(plaintext.utf8))
    }

    // MARK: - 出站加密与发送

    private func encryptForPeer(peerId: String, payload: MessagePayload) async throws -> (envelope: String, kind: String) {
        let plaintext = String(decoding: try EchoJSON.encoder.encode(payload), as: UTF8.self)
        if let session = try db.loadSession(peerId: peerId) {
            let encrypted = try crypto.encrypt(sessionPickle: session, plaintext: plaintext)
            try db.saveSession(peerId: peerId, pickle: encrypted.sessionPickle)
            return (encrypted.envelope, CryptoService.envelopeKind(encrypted.envelope))
        }
        let bundle = try await fetchBundle(peerId: peerId)
        let current = try loadOrCreateAccount()
        let sessionPickle = try crypto.createOutbound(
            accountPickle: current.pickle,
            identityKey: bundle.identityKey,
            oneTimeKey: bundle.oneTimeKey
        )
        let encrypted = try crypto.encrypt(sessionPickle: sessionPickle, plaintext: plaintext)
        try db.saveSession(peerId: peerId, pickle: encrypted.sessionPickle)
        return (encrypted.envelope, "prekey")
    }

    @discardableResult
    public func sendText(_ text: String, to peerId: String) async throws -> StoredMessage {
        try await send(payload: .makeText(text), to: peerId)
    }

    /// 乐观发送：先落库 pending，再加密发送；失败标 failed 可 resend（client_msg_id 幂等）。
    @discardableResult
    public func send(payload: MessagePayload, to peerId: String) async throws -> StoredMessage {
        let client = try requireWS()
        let clientMsgId = UUID().uuidString.lowercased()
        let encrypted: (envelope: String, kind: String)
        do {
            encrypted = try await encryptForPeer(peerId: peerId, payload: payload)
        } catch {
            lastError = error.localizedDescription
            throw error
        }
        let pending = StoredMessage(
            clientMsgId: clientMsgId,
            peerId: peerId,
            direction: .outgoing,
            payload: payload,
            status: .pending,
            createdAt: nowMillis()
        )
        _ = try db.insertMessage(pending)
        refreshFromDB()
        do {
            let reply = try await client.request("message.send", [
                "client_msg_id": .string(clientMsgId),
                "to": .string(peerId),
                "envelope_kind": .string(encrypted.kind),
                "envelope": .string(encrypted.envelope),
            ])
            let sent = try decode(SendReply.self, from: reply)
            try db.updateMessage(clientMsgId: clientMsgId, status: .sent, serverId: sent.messageId, createdAt: sent.createdAt)
        } catch {
            try? db.updateMessage(clientMsgId: clientMsgId, status: .failed, serverId: nil, createdAt: nil)
            refreshFromDB()
            lastError = error.localizedDescription
            throw error
        }
        refreshFromDB()
        return try db.message(clientMsgId: clientMsgId) ?? pending
    }

    public func resend(clientMsgId: String) async throws {
        let client = try requireWS()
        guard let message = try db.message(clientMsgId: clientMsgId), message.direction == .outgoing else {
            throw EngineError.messageNotFound
        }
        let encrypted = try await encryptForPeer(peerId: message.peerId, payload: message.payload)
        try db.updateMessage(clientMsgId: clientMsgId, status: .pending, serverId: nil, createdAt: nil)
        refreshFromDB()
        do {
            let reply = try await client.request("message.send", [
                "client_msg_id": .string(clientMsgId),
                "to": .string(message.peerId),
                "envelope_kind": .string(encrypted.kind),
                "envelope": .string(encrypted.envelope),
            ])
            let sent = try decode(SendReply.self, from: reply)
            try db.updateMessage(clientMsgId: clientMsgId, status: .sent, serverId: sent.messageId, createdAt: sent.createdAt)
        } catch {
            try? db.updateMessage(clientMsgId: clientMsgId, status: .failed, serverId: nil, createdAt: nil)
            refreshFromDB()
            lastError = error.localizedDescription
            throw error
        }
        refreshFromDB()
    }

    // MARK: - 已读 / 当前会话 / 输入中

    public func openConversation(peerId: String) {
        activePeerID = peerId
        loadMessages(peerId: peerId)
    }

    public func closeConversation() {
        activePeerID = nil
    }

    public func markRead(peerId: String) async {
        guard let me else { return }
        do {
            guard let upTo = try db.unreadMaxServerId(peerId: peerId) else { return }
            _ = try db.markIncomingRead(peerId: peerId, upToServerId: upTo, now: nowMillis())
            refreshFromDB()
            _ = try? await ws?.request("message.read", [
                "conversation_id": .string(ConversationID.make(me.id, peerId)),
                "up_to_id": .number(Double(upTo)),
            ])
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func setTyping(_ active: Bool, to peerId: String) {
        guard let ws else { return }
        Task { await ws.post("typing", ["to": .string(peerId), "active": .bool(active)]) }
    }

    // MARK: - 加密附件

    /// 服务端按密文体积限 25 MB；AES-GCM 密文多出 12 字节 nonce + 16 字节 tag。
    public static let maxAttachmentBytes = 25 * 1024 * 1024 - 28

    @discardableResult
    public func sendAttachment(_ fileURL: URL, to peerId: String) async throws -> StoredMessage {
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize <= Int64(Self.maxAttachmentBytes) else { throw EngineError.attachmentTooLarge }
        guard let token else { throw EngineError.notAuthenticated }
        let prepared = try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: fileURL)
            let key = try AESGCMBox.randomBytes(32)
            let nonce = try AESGCMBox.randomBytes(12)
            let sealed = try AESGCMBox.seal(data, key: key, nonce: nonce)
            return (data: data, key: key, nonce: nonce, sealed: sealed)
        }.value
        let uploaded: (id: String, size: Int)
        do {
            uploaded = try await api.uploadFile(data: prepared.sealed, token: token)
        } catch {
            lastError = error.localizedDescription
            throw error
        }
        cacheAttachment(prepared.data, fileId: uploaded.id)
        let type = UTType(filenameExtension: fileURL.pathExtension)
        let ref = FileRef(
            id: uploaded.id,
            key: prepared.key.base64EncodedString(),
            nonce: prepared.nonce.base64EncodedString(),
            name: fileURL.lastPathComponent,
            mime: type?.preferredMIMEType ?? "application/octet-stream",
            size: Int64(prepared.data.count)
        )
        let payload: MessagePayload = (type?.conforms(to: .image) ?? false) ? .makeImage(ref) : .makeFile(ref)
        return try await send(payload: payload, to: peerId)
    }

    /// 下载并用 FileRef 里的密钥解密，明文再以本地主密钥加密后缓存到 dataDir/attachments/<id>。
    public func attachmentData(for file: FileRef) async throws -> Data {
        if let cached = cachedAttachment(fileId: file.id) { return cached }
        guard let token else { throw EngineError.notAuthenticated }
        let sealed = try await api.downloadFile(id: file.id, token: token)
        guard let key = Data(base64Encoded: file.key) else {
            throw CipherError(message: "invalid file key")
        }
        let plain = try await Task.detached(priority: .userInitiated) {
            try AESGCMBox.open(sealed, key: key)
        }.value
        cacheAttachment(plain, fileId: file.id)
        return plain
    }

    private func attachmentCacheURL(fileId: String) -> URL {
        config.dataDir.appendingPathComponent("attachments", isDirectory: true)
            .appendingPathComponent(fileId)
    }

    private func cachedAttachment(fileId: String) -> Data? {
        guard Self.isCacheableFileId(fileId) else { return nil }
        guard let sealed = try? Data(contentsOf: attachmentCacheURL(fileId: fileId)) else { return nil }
        return try? AESGCMBox.open(sealed, key: cacheKey)
    }

    private func cacheAttachment(_ data: Data, fileId: String) {
        guard Self.isCacheableFileId(fileId) else { return }
        guard let nonce = try? AESGCMBox.randomBytes(12),
              let sealed = try? AESGCMBox.seal(data, key: cacheKey, nonce: nonce) else { return }
        let url = attachmentCacheURL(fileId: fileId)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.removeItem(at: url)
        _ = FileManager.default.createFile(atPath: url.path, contents: sealed, attributes: [.posixPermissions: 0o600])
    }

    private func clearAttachmentCache() {
        try? FileManager.default.removeItem(at: config.dataDir.appendingPathComponent("attachments", isDirectory: true))
    }

    /// 对方可伪造 FileRef.id，只允许服务端格式的 32 位十六进制，避免缓存路径穿越。
    private static func isCacheableFileId(_ id: String) -> Bool {
        id.count == 32 && id.allSatisfy(\.isHexDigit)
    }

    // MARK: - 安全码 / 屏蔽 / 草稿 / 本地搜索

    public func safetyNumber(for peerId: String) throws -> String {
        let current = try loadOrCreateAccount()
        guard let other = try db.contactIdentityKey(userId: peerId) else {
            throw EngineError.missingIdentityKey
        }
        return try crypto.safetyNumber(identityKey: current.identityKey, otherIdentityKey: other)
    }

    public func acknowledgeIdentityWarning(peerId: String) {
        identityWarnings.removeValue(forKey: peerId)
    }

    public func refreshBlocks() async throws {
        let data = try await requireWS().request("blocks.list")
        blockedUserIds = Set(try decode(BlocksReply.self, from: data).userIds)
    }

    public func block(userId: String) async throws {
        _ = try await requireWS().request("block.add", ["user_id": .string(userId)])
        blockedUserIds.insert(userId)
    }

    public func unblock(userId: String) async throws {
        _ = try await requireWS().request("block.remove", ["user_id": .string(userId)])
        blockedUserIds.remove(userId)
    }

    public func draft(for peerId: String) -> String {
        (try? db.draft(peerId: peerId)) ?? ""
    }

    public func saveDraft(_ text: String, for peerId: String) {
        try? db.setDraft(peerId: peerId, text: text.isEmpty ? nil : text)
    }

    public func searchMessages(_ query: String) -> [StoredMessage] {
        (try? db.searchMessages(query: query)) ?? []
    }

    // MARK: - 联系人 / 资料

    @discardableResult
    public func addContact(userId: String) async throws -> UserPublic {
        let data = try await requireWS().request("contacts.add", ["user_id": .string(userId)])
        let reply = try decode(ContactReply.self, from: data)
        try db.upsertContact(reply.contact)
        refreshFromDB()
        return reply.contact
    }

    public func removeContact(userId: String) async throws {
        _ = try await requireWS().request("contacts.remove", ["user_id": .string(userId)])
        try db.removeContact(userId: userId)
        refreshFromDB()
    }

    public func refreshContacts() async throws {
        let data = try await requireWS().request("contacts.list")
        let reply = try decode(ContactsReply.self, from: data)
        for contact in reply.contacts {
            try db.upsertContact(contact)
        }
        refreshFromDB()
    }

    public func searchUsers(_ query: String) async throws -> [UserPublic] {
        let data = try await requireWS().request("users.search", ["query": .string(query)])
        return try decode(UsersReply.self, from: data).users
    }

    @discardableResult
    public func updateProfile(displayName: String?, avatar: String?, signature: String?) async throws -> UserPublic {
        var data: [String: JSONValue] = [:]
        if let displayName { data["display_name"] = .string(displayName) }
        if let avatar { data["avatar"] = .string(avatar) }
        if let signature { data["signature"] = .string(signature) }
        let reply = try await requireWS().request("profile.update", data)
        let user = try decode(UserPublic.self, from: reply)
        me = user
        return user
    }

    // MARK: - 服务端事件

    private func handle(event: EventFrame) {
        switch event.event {
        case "message.new":
            guard let newMessage = try? decode(NewMessageEvent.self, from: event.data) else { return }
            let dto = MessageDto(
                id: newMessage.messageId,
                clientMsgId: nil,
                from: newMessage.from,
                to: me?.id ?? "",
                envelopeKind: newMessage.envelopeKind,
                envelope: newMessage.envelope,
                createdAt: newMessage.createdAt,
                readAt: nil
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.processIncoming(dto: dto)
                } catch {
                    self.lastError = error.localizedDescription
                }
            }
        case "message.read":
            guard let read = try? decode(ReadEvent.self, from: event.data) else { return }
            try? db.markOutgoingRead(peerId: read.by, upToServerId: read.upToId, now: nowMillis())
            refreshFromDB()
        case "typing":
            guard let typing = try? decode(TypingEvent.self, from: event.data) else { return }
            if typing.active {
                typingPeers.insert(typing.from)
            } else {
                typingPeers.remove(typing.from)
            }
        case "presence":
            guard let presence = try? decode(PresenceEvent.self, from: event.data) else { return }
            try? db.setOnline(userId: presence.userId, online: presence.online)
            contacts = (try? db.contacts()) ?? []
        case "contact.added":
            guard let added = try? decode(ContactEvent.self, from: event.data) else { return }
            try? db.upsertContact(added.user)
            refreshFromDB()
        case "contact.removed":
            guard let removed = try? decode(ContactRemovedEvent.self, from: event.data) else { return }
            try? db.removeContact(userId: removed.userId)
            refreshFromDB()
        default:
            break
        }
    }

    // MARK: - 本地状态刷新

    private func refreshFromDB() {
        contacts = (try? db.contacts()) ?? []
        conversations = (try? db.conversationSummaries()) ?? []
        var peers = Set(conversations.map(\.peerId))
        peers.formUnion(messagesByPeer.keys)
        if let activePeerID { peers.insert(activePeerID) }
        for peer in peers {
            messagesByPeer[peer] = (try? db.messages(peerId: peer)) ?? []
        }
    }

    private func loadMessages(peerId: String) {
        messagesByPeer[peerId] = (try? db.messages(peerId: peerId)) ?? []
    }
}
