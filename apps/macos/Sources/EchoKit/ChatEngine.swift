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
    case invalidFileId
    case insecureServerURL
    case groupNotFound

    public var errorDescription: String? {
        switch self {
        case .notAuthenticated: return "尚未登录"
        case .notConnected: return "未连接到服务器"
        case .noSession: return "缺少加密会话"
        case .messageNotFound: return "找不到该消息"
        case .missingIdentityKey: return "尚未获取到对方的安全码"
        case .attachmentTooLarge: return "文件超过 25 MB 上限"
        case .invalidFileId: return "附件标识无效"
        case .insecureServerURL: return "远程服务器必须使用 https://"
        case .groupNotFound: return "群聊不存在或已退出"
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
    public private(set) var groups: [GroupDto] = []
    public private(set) var conversations: [ConversationSummary] = []
    public private(set) var messagesByPeer: [String: [StoredMessage]] = [:]
    public private(set) var typingPeers: Set<String> = []
    /// peerId → 提示文案（TOFU 身份码变更等）
    public private(set) var identityWarnings: [String: String] = [:]
    public private(set) var blockedUserIds: Set<String> = []
    /// peerId → 草稿文本（侧栏会话行显示「草稿：」）
    public private(set) var drafts: [String: String] = [:]
    /// peerId → 本地备注名（只存本机，不上传服务器）
    public private(set) var contactRemarks: [String: String] = [:]
    /// 置顶 / 免打扰会话（只存本机）
    public private(set) var pinnedPeerIds: Set<String> = []
    public private(set) var mutedPeerIds: Set<String> = []
    /// 联系人标签（只存本机）：user_id → 标签数组
    public private(set) var contactTags: [String: [String]] = [:]
    /// 收藏的消息快照（新的在前）
    public private(set) var favorites: [FavoriteItem] = []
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
    /// 每次 connectAndSync/logout 递增；过期的连接流程在 await 恢复后发现代际不符即中止
    @ObservationIgnored private var sessionGeneration = 0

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
        let generation = sessionGeneration
        let auth = try await api.register(username: username, password: password, displayName: displayName)
        try ensureCurrent(generation)
        try await completeAuth(auth)
    }

    public func login(username: String, password: String) async throws {
        let generation = sessionGeneration
        let auth = try await api.login(username: username, password: password)
        // 认证请求在途时若已 shutdown/切换服务器：丢弃过期响应，避免写 token 与误清库
        try ensureCurrent(generation)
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

    /// 先清本地再通知服务端；网络慢或失败也不阻塞登出界面
    public func logout() async {
        sessionGeneration += 1
        let oldToken = token
        await clearLocalSession()
        if let oldToken {
            let api = self.api
            Task.detached { await api.logout(token: oldToken) }
        }
    }

    /// 释放连接与后台任务，不动本地数据与 token（切换服务器时用）
    public func shutdown() async {
        sessionGeneration += 1
        reconnectTask?.cancel()
        reconnectTask = nil
        await ws?.disconnect()
        ws = nil
        onIncomingMessage = nil
        lastError = nil
        phase = .loggedOut
    }

    /// ConnectingView 上的重试入口
    public func retryConnection() async {
        guard token != nil else { return }
        lastError = nil
        do {
            try await connectAndSync()
        } catch {
            // connectAndSync 内部已记录错误并调度重连
        }
    }

    /// 清掉账号绑定的本机数据与会话状态；Olm 身份保留在同设备上，重登不换安全码
    private func clearLocalSession() async {
        reconnectTask?.cancel()
        reconnectTask = nil
        await ws?.disconnect()
        ws = nil
        token = nil
        keychain.deleteToken()
        account = nil
        try? db.clearUserData()
        me = nil
        contacts = []
        groups = []
        conversations = []
        messagesByPeer = [:]
        typingPeers = []
        identityWarnings = [:]
        blockedUserIds = []
        drafts = [:]
        contactRemarks = [:]
        pinnedPeerIds = []
        mutedPeerIds = []
        contactTags = [:]
        favorites = []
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

    private func ensureCurrent(_ generation: Int) throws {
        if generation != sessionGeneration { throw CancellationError() }
    }

    private func connectAndSync() async throws {
        guard let token else { throw EngineError.notAuthenticated }
        sessionGeneration += 1
        let generation = sessionGeneration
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
            try ensureCurrent(generation)
            let authData = try await client.request("auth", ["token": .string(token)])
            try ensureCurrent(generation)
            let authOk = try decode(AuthOkData.self, from: authData)
            // 同一数据目录换了账号：清空旧账号的身份、联系人与消息，避免串库
            if let previousOwner = try db.setting("owner_user_id"), previousOwner != authOk.user.id {
                try db.wipe()
                account = nil
                typingPeers = []
                identityWarnings = [:]
                blockedUserIds = []
                drafts = [:]
                contactRemarks = [:]
                pinnedPeerIds = []
                mutedPeerIds = []
                contactTags = [:]
                favorites = []
                messagesByPeer = [:]
                conversations = []
                groups = []
            }
            try db.setSetting("owner_user_id", authOk.user.id)
            me = authOk.user
            for contact in authOk.contacts {
                try db.upsertContact(contact)
            }
            let otkCount = try await publishKeys()
            try ensureCurrent(generation)
            try await refreshGroups()
            try ensureCurrent(generation)
            try await syncAll()
            try ensureCurrent(generation)
            try? await refreshBlocks()
            if otkCount < 10 {
                try await replenishOneTimeKeys()
                try ensureCurrent(generation)
            }
            try await flushPendingOutgoing()
            try ensureCurrent(generation)
            reconnectAttempt = 0
            lastError = nil
            phase = .synced
            refreshFromDB()
        } catch {
            if generation != sessionGeneration { throw CancellationError() }
            lastError = error.localizedDescription
            if case WSClientError.server(let code, _) = error, code == "AUTH_INVALID" {
                await clearLocalSession()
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
        var afterId = try db.syncCursor()
        var stored = false
        while true {
            let data = try await client.request("sync", [
                "after_id": .number(Double(afterId)),
                "limit": .number(200),
            ])
            let page = try decode(SyncReply.self, from: data)
            for dto in page.messages {
                try await processIncoming(dto: dto, live: false, refresh: false)
                afterId = max(afterId, dto.id)
                try db.setSyncCursor(afterId)
                stored = true
            }
            if !page.hasMore { break }
        }
        if stored { refreshFromDB() }
    }

    // MARK: - 入站解密

    private func processIncoming(dto: MessageDto, live: Bool, refresh: Bool = true) async throws {
        if try db.messageExists(serverId: dto.id) { return }
        let clientMsgId = dto.clientMsgId ?? "srv-\(dto.id)"
        if try db.messageExists(clientMsgId: clientMsgId) { return }
        // 群聊会话以群 id 为 peerId，Olm 会话仍按发送者逐对建立；私聊两者相同
        let senderId = dto.from
        let peerId = dto.groupId ?? dto.from
        let payload: MessagePayload
        do {
            if dto.envelopeKind == "prekey" {
                if let session = try db.loadSession(peerId: senderId),
                   let decrypted = try? crypto.decrypt(sessionPickle: session, envelope: dto.envelope) {
                    try db.saveSession(peerId: senderId, pickle: decrypted.sessionPickle)
                    payload = try decodePayload(decrypted.plaintext)
                } else {
                    let inbound = try await decryptInboundPrekey(peerId: senderId, envelope: dto.envelope)
                    let current = try loadOrCreateAccount()
                    let updated = StoredAccount(identityKey: current.identityKey, signingKey: current.signingKey, pickle: inbound.accountPickle)
                    try db.saveAccount(updated)
                    account = updated
                    try db.saveSession(peerId: senderId, pickle: inbound.sessionPickle)
                    payload = try decodePayload(inbound.plaintext)
                }
            } else {
                guard let session = try db.loadSession(peerId: senderId) else { throw EngineError.noSession }
                let decrypted = try crypto.decrypt(sessionPickle: session, envelope: dto.envelope)
                try db.saveSession(peerId: senderId, pickle: decrypted.sessionPickle)
                payload = try decodePayload(decrypted.plaintext)
            }
        } catch {
            payload = .undecryptable
        }
        let message = StoredMessage(
            clientMsgId: clientMsgId,
            serverId: dto.id,
            peerId: peerId,
            senderId: senderId,
            direction: .incoming,
            payload: payload,
            status: .received,
            createdAt: dto.createdAt,
            readAt: dto.readAt
        )
        try db.insertMessage(message)
        if refresh { refreshFromDB() }
        // 离线补拉的历史消息不弹本地通知，只有实时推送才通知
        if live, let stored = try? db.message(clientMsgId: clientMsgId) {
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

    /// 乐观发送：先落库 pending，再加密发送并把信封存回该行；失败标 failed 可 resend（client_msg_id 幂等）。
    @discardableResult
    public func send(payload: MessagePayload, to peerId: String) async throws -> StoredMessage {
        if EchoProtocol.isGroupID(peerId) {
            return try await sendGroup(payload: payload, to: peerId)
        }
        let client = try requireWS()
        let clientMsgId = UUID().uuidString.lowercased()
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
        let encrypted: (envelope: String, kind: String)
        do {
            encrypted = try await encryptForPeer(peerId: peerId, payload: payload)
            try db.setOutgoingEnvelope(clientMsgId: clientMsgId, envelope: encrypted.envelope, envelopeKind: encrypted.kind)
            let reply = try await client.request("message.send", [
                "client_msg_id": .string(clientMsgId),
                "to": .string(peerId),
                "envelope_kind": .string(encrypted.kind),
                "envelope": .string(encrypted.envelope),
            ])
            let sent = try decode(SendReply.self, from: reply)
            try db.updateMessage(clientMsgId: clientMsgId, status: .sent, serverId: sent.messageId, createdAt: sent.createdAt)
        } catch {
            if Self.isConnectivityError(error) {
                // 断线不判失败：留在 pending，重连后由 flushPendingOutgoing 按序补发
                refreshFromDB()
                return try db.message(clientMsgId: clientMsgId) ?? pending
            }
            try? db.updateMessage(clientMsgId: clientMsgId, status: .failed, serverId: nil, createdAt: nil)
            refreshFromDB()
            lastError = error.localizedDescription
            throw error
        }
        refreshFromDB()
        return try db.message(clientMsgId: clientMsgId) ?? pending
    }

    /// 群聊乐观发送：逐成员 Olm 扇出后一次 group.send；pending 落库与私聊一致
    @discardableResult
    private func sendGroup(payload: MessagePayload, to groupId: String) async throws -> StoredMessage {
        let clientMsgId = UUID().uuidString.lowercased()
        let pending = StoredMessage(
            clientMsgId: clientMsgId,
            peerId: groupId,
            direction: .outgoing,
            payload: payload,
            status: .pending,
            createdAt: nowMillis()
        )
        _ = try db.insertMessage(pending)
        refreshFromDB()
        do {
            let sent = try await deliverGroup(clientMsgId: clientMsgId, groupId: groupId, payload: payload)
            try db.updateMessage(clientMsgId: clientMsgId, status: .sent, serverId: sent.messageId > 0 ? sent.messageId : nil, createdAt: sent.createdAt)
        } catch {
            if Self.isConnectivityError(error) {
                // 断线不判失败：留在 pending，重连后由 flushPendingOutgoing 按序补发
                refreshFromDB()
                return try db.message(clientMsgId: clientMsgId) ?? pending
            }
            try? db.updateMessage(clientMsgId: clientMsgId, status: .failed, serverId: nil, createdAt: nil)
            refreshFromDB()
            lastError = error.localizedDescription
            throw error
        }
        refreshFromDB()
        return try db.message(clientMsgId: clientMsgId) ?? pending
    }

    /// 把明文逐个成员加密成信封并调用 group.send；单个成员加密失败跳过，全失败才报错
    private func deliverGroup(clientMsgId: String, groupId: String, payload: MessagePayload) async throws -> SendReply {
        let client = try requireWS()
        guard let me else { throw EngineError.notAuthenticated }
        guard let group = try db.group(id: groupId) else { throw EngineError.groupNotFound }
        var envelopes: [GroupEnvelope] = []
        var lastFailure: Error?
        for member in group.members where member.id != me.id {
            do {
                let encrypted = try await encryptForPeer(peerId: member.id, payload: payload)
                envelopes.append(GroupEnvelope(to: member.id, envelopeKind: encrypted.kind, envelope: encrypted.envelope))
            } catch {
                lastFailure = error
            }
        }
        guard !envelopes.isEmpty else {
            throw lastFailure ?? EngineError.noSession
        }
        let data = try await client.request("group.send", [
            "client_msg_id": .string(clientMsgId),
            "group_id": .string(groupId),
            "envelopes": .array(envelopes.map { envelope in
                .object([
                    "to": .string(envelope.to),
                    "envelope_kind": .string(envelope.envelopeKind),
                    "envelope": .string(envelope.envelope),
                ])
            }),
        ])
        return try decode(SendReply.self, from: data)
    }

    public func resend(clientMsgId: String) async throws {
        let client = try requireWS()
        guard let message = try db.message(clientMsgId: clientMsgId), message.direction == .outgoing else {
            throw EngineError.messageNotFound
        }
        guard message.status != .sent else { return }
        try db.updateMessage(clientMsgId: clientMsgId, status: .pending, serverId: nil, createdAt: nil)
        refreshFromDB()
        do {
            let sent: SendReply
            if EchoProtocol.isGroupID(message.peerId) {
                // 群消息不存单份信封：重发时重新扇出（服务端按 (sender, client_msg_id, receiver) 幂等，已入库的信封不会被覆盖）
                sent = try await deliverGroup(clientMsgId: clientMsgId, groupId: message.peerId, payload: message.payload)
            } else {
                let encrypted: (envelope: String, kind: String)
                if let envelope = message.envelope, let kind = message.envelopeKind {
                    encrypted = (envelope, kind)
                } else {
                    encrypted = try await encryptForPeer(peerId: message.peerId, payload: message.payload)
                    try db.setOutgoingEnvelope(clientMsgId: clientMsgId, envelope: encrypted.envelope, envelopeKind: encrypted.kind)
                }
                let reply = try await client.request("message.send", [
                    "client_msg_id": .string(clientMsgId),
                    "to": .string(message.peerId),
                    "envelope_kind": .string(encrypted.kind),
                    "envelope": .string(encrypted.envelope),
                ])
                sent = try decode(SendReply.self, from: reply)
            }
            try db.updateMessage(clientMsgId: clientMsgId, status: .sent, serverId: sent.messageId > 0 ? sent.messageId : nil, createdAt: sent.createdAt)
        } catch {
            if Self.isConnectivityError(error) {
                // 断线重试同样转为排队，重连后按序补发
                refreshFromDB()
                return
            }
            try? db.updateMessage(clientMsgId: clientMsgId, status: .failed, serverId: nil, createdAt: nil)
            refreshFromDB()
            lastError = error.localizedDescription
            throw error
        }
        refreshFromDB()
    }

    /// 断线类错误（未连接、连接已断开、URLSession 网络错误）；服务端拒绝不在此列
    static func isConnectivityError(_ error: Error) -> Bool {
        if error is URLError { return true }
        if let engineError = error as? EngineError { return engineError == .notConnected }
        if let wsError = error as? WSClientError {
            switch wsError {
            case .notConnected, .closed, .timeout: return true
            case .badFrame, .server: return false
            }
        }
        return false
    }

    /// 重连成功后按写入顺序补发 pending 出站消息；再次断线抛出由 connectAndSync 调度重连
    private func flushPendingOutgoing() async throws {
        let pending = (try? db.pendingOutgoingMessages()) ?? []
        guard !pending.isEmpty else { return }
        let client = try requireWS()
        var changed = false
        defer {
            if changed { refreshFromDB() }
        }
        for message in pending {
            do {
                let sent: SendReply
                if EchoProtocol.isGroupID(message.peerId) {
                    sent = try await deliverGroup(clientMsgId: message.clientMsgId, groupId: message.peerId, payload: message.payload)
                } else {
                    let envelope: (envelope: String, kind: String)
                    if let stored = message.envelope, let kind = message.envelopeKind {
                        envelope = (stored, kind)
                    } else {
                        envelope = try await encryptForPeer(peerId: message.peerId, payload: message.payload)
                        try db.setOutgoingEnvelope(clientMsgId: message.clientMsgId, envelope: envelope.envelope, envelopeKind: envelope.kind)
                    }
                    let reply = try await client.request("message.send", [
                        "client_msg_id": .string(message.clientMsgId),
                        "to": .string(message.peerId),
                        "envelope_kind": .string(envelope.kind),
                        "envelope": .string(envelope.envelope),
                    ])
                    sent = try decode(SendReply.self, from: reply)
                }
                try db.updateMessage(clientMsgId: message.clientMsgId, status: .sent, serverId: sent.messageId > 0 ? sent.messageId : nil, createdAt: sent.createdAt)
                changed = true
            } catch {
                if Self.isConnectivityError(error) { throw error }
                // 服务端拒绝（如 BLOCKED）：标失败留给用户手动重试，不影响后续消息
                try? db.updateMessage(clientMsgId: message.clientMsgId, status: .failed, serverId: nil, createdAt: nil)
                changed = true
            }
        }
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
            // 群聊暂不支持已读回执：只做本地已读
            guard !EchoProtocol.isGroupID(peerId) else { return }
            _ = try? await ws?.request("message.read", [
                "conversation_id": .string(ConversationID.make(me.id, peerId)),
                "up_to_id": .number(Double(upTo)),
            ])
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func setTyping(_ active: Bool, to peerId: String) {
        // 群聊暂不支持输入中提示
        guard !EchoProtocol.isGroupID(peerId), let ws else { return }
        Task { await ws.post("typing", ["to": .string(peerId), "active": .bool(active)]) }
    }

    // MARK: - 加密附件

    /// 服务端按密文体积限 25 MB；AES-GCM 密文多出 12 字节 nonce + 16 字节 tag。
    public static let maxAttachmentBytes = 25 * 1024 * 1024 - 28

    @discardableResult
    public func sendAttachment(_ fileURL: URL, to peerId: String) async throws -> StoredMessage {
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let maxBytes = Self.maxAttachmentBytes
        guard fileSize <= Int64(maxBytes) else { throw EngineError.attachmentTooLarge }
        guard let token else { throw EngineError.notAuthenticated }
        let prepared = try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: fileURL)
            guard data.count <= maxBytes else { throw EngineError.attachmentTooLarge }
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
        guard Self.isCacheableFileId(file.id) else { throw EngineError.invalidFileId }
        if let cached = cachedAttachment(fileId: file.id) { return cached }
        guard let token else { throw EngineError.notAuthenticated }
        guard let key = Data(base64Encoded: file.key), key.count == 32 else {
            throw CipherError(message: "invalid file key")
        }
        let sealed = try await api.downloadFile(id: file.id, token: token)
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
        if text.isEmpty {
            drafts.removeValue(forKey: peerId)
        } else {
            drafts[peerId] = text
        }
    }

    public func searchMessages(_ query: String) -> [StoredMessage] {
        (try? db.searchMessages(query: query)) ?? []
    }

    // MARK: - 置顶 / 免打扰 / 标签 / 收藏（只存本机）

    public func isPinned(_ peerId: String) -> Bool { pinnedPeerIds.contains(peerId) }
    public func isMuted(_ peerId: String) -> Bool { mutedPeerIds.contains(peerId) }

    public func setPinned(_ pinned: Bool, for peerId: String) {
        try? db.setPinned(peerId: peerId, pinned)
        refreshFromDB()
    }

    public func setMuted(_ muted: Bool, for peerId: String) {
        try? db.setMuted(peerId: peerId, muted)
        refreshFromDB()
    }

    /// 标签 → 人数（只统计仍是联系人的用户），按名称排序
    public var tagCounts: [(name: String, count: Int)] {
        let contactIds = Set(contacts.map(\.id))
        var counts: [String: Int] = [:]
        for (userId, tags) in contactTags where contactIds.contains(userId) {
            for tag in tags { counts[tag, default: 0] += 1 }
        }
        return counts
            .map { (name: $0.key, count: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func setContactTags(_ tags: [String], for userId: String) {
        let cleaned = tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        try? db.setContactTags(userId: userId, tags: cleaned)
        refreshFromDB()
    }

    public func renameTag(_ old: String, to new: String) {
        let cleaned = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned != old else { return }
        try? db.renameTag(from: old, to: cleaned)
        refreshFromDB()
    }

    public func deleteTag(_ name: String) {
        try? db.deleteTag(name)
        refreshFromDB()
    }

    public func isFavorited(_ clientMsgId: String) -> Bool {
        favorites.contains { $0.clientMsgId == clientMsgId }
    }

    public func favorite(_ message: StoredMessage) {
        try? db.addFavorite(message)
        favorites = (try? db.favorites()) ?? []
    }

    public func unfavorite(clientMsgId: String) {
        try? db.removeFavorite(clientMsgId: clientMsgId)
        favorites = (try? db.favorites()) ?? []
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

    /// 设置或清除联系人备注名（只影响本机显示；空白串等同清除）
    public func setContactRemark(_ remark: String?, for userId: String) {
        let trimmed = remark?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try? db.setContactRemark(userId: userId, remark: trimmed.isEmpty ? nil : trimmed)
        refreshFromDB()
    }

    /// 会话显示名：群聊取群名，私聊备注名优先、其次联系人昵称；未知会话回退 id 前缀
    public func displayName(for peerId: String) -> String {
        if let group = groups.first(where: { $0.id == peerId }) {
            return group.name.isEmpty ? "群聊" : group.name
        }
        if let remark = contactRemarks[peerId], !remark.isEmpty { return remark }
        if let contact = contacts.first(where: { $0.id == peerId }) { return contact.displayName }
        return String(peerId.prefix(8))
    }

    /// 群内发言者显示名：备注名 → 联系人昵称 → 群成员昵称 → id 前缀
    public func memberName(for userId: String) -> String {
        if let remark = contactRemarks[userId], !remark.isEmpty { return remark }
        if let contact = contacts.first(where: { $0.id == userId }) { return contact.displayName }
        for group in groups {
            if let member = group.members.first(where: { $0.id == userId }), !member.displayName.isEmpty {
                return member.displayName
            }
        }
        return String(userId.prefix(8))
    }

    // MARK: - 群聊

    /// 服务端回「unknown command」：新版客户端连旧版服务端时该命令不存在
    static func isUnknownCommand(_ error: Error) -> Bool {
        guard case WSClientError.server(let code, let message) = error else { return false }
        return code == "BAD_REQUEST" && message.hasPrefix("unknown command")
    }

    public func refreshGroups() async throws {
        do {
            let data = try await requireWS().request("groups.list")
            let reply = try decode(GroupsReply.self, from: data)
            try db.syncGroups(reply.groups)
            refreshFromDB()
        } catch {
            // 旧版服务端没有群聊命令：跳过群同步，别让整条连接卡进重连循环
            if !Self.isUnknownCommand(error) { throw error }
        }
    }

    @discardableResult
    public func createGroup(name: String?, memberIds: [String]) async throws -> GroupDto {
        var payload: [String: JSONValue] = ["member_ids": .array(memberIds.map { .string($0) })]
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            payload["name"] = .string(trimmed)
        }
        let data = try await requireWS().request("group.create", payload)
        let group = try decode(GroupReply.self, from: data).group
        try db.upsertGroup(group)
        refreshFromDB()
        return group
    }

    public func renameGroup(_ groupId: String, name: String) async throws {
        let data = try await requireWS().request("group.update", [
            "group_id": .string(groupId),
            "name": .string(name),
        ])
        let group = try decode(GroupReply.self, from: data).group
        try db.upsertGroup(group)
        refreshFromDB()
    }

    public func addGroupMembers(_ groupId: String, userIds: [String]) async throws {
        let data = try await requireWS().request("group.add_members", [
            "group_id": .string(groupId),
            "user_ids": .array(userIds.map { .string($0) }),
        ])
        let group = try decode(GroupReply.self, from: data).group
        try db.upsertGroup(group)
        refreshFromDB()
    }

    public func removeGroupMember(_ groupId: String, userId: String) async throws {
        let data = try await requireWS().request("group.remove_members", [
            "group_id": .string(groupId),
            "user_ids": .array([.string(userId)]),
        ])
        let group = try decode(GroupReply.self, from: data).group
        try db.upsertGroup(group)
        refreshFromDB()
    }

    public func leaveGroup(_ groupId: String) async throws {
        _ = try await requireWS().request("group.leave", ["group_id": .string(groupId)])
        try db.deleteGroup(id: groupId)
        if activePeerID == groupId { activePeerID = nil }
        refreshFromDB()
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
        guard token != nil else { return }
        switch event.event {
        case "message.new":
            guard let newMessage = try? decode(NewMessageEvent.self, from: event.data) else { return }
            let dto = MessageDto(
                id: newMessage.messageId,
                clientMsgId: newMessage.clientMsgId,
                from: newMessage.from,
                to: me?.id ?? "",
                envelopeKind: newMessage.envelopeKind,
                envelope: newMessage.envelope,
                createdAt: newMessage.createdAt,
                readAt: nil,
                groupId: newMessage.groupId
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.processIncoming(dto: dto, live: true)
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
        case "contact.added", "contact.updated":
            guard let added = try? decode(ContactEvent.self, from: event.data) else { return }
            try? db.upsertContact(added.user)
            refreshFromDB()
        case "contact.removed":
            guard let removed = try? decode(ContactRemovedEvent.self, from: event.data) else { return }
            try? db.removeContact(userId: removed.userId)
            identityWarnings.removeValue(forKey: removed.userId)
            refreshFromDB()
        case "group.created", "group.updated":
            guard let updated = try? decode(GroupEvent.self, from: event.data) else { return }
            try? db.upsertGroup(updated.group)
            refreshFromDB()
        case "group.removed":
            guard let removed = try? decode(GroupRemovedEvent.self, from: event.data) else { return }
            try? db.deleteGroup(id: removed.groupId)
            messagesByPeer.removeValue(forKey: removed.groupId)
            if activePeerID == removed.groupId { activePeerID = nil }
            refreshFromDB()
        default:
            break
        }
    }

    // MARK: - 本地状态刷新

    private func refreshFromDB() {
        contacts = (try? db.contacts()) ?? []
        groups = (try? db.groups()) ?? []
        var summaries = (try? db.conversationSummaries()) ?? []
        // 会话列表由消息表推出；刚建的群还没有消息也要立刻出现在列表里
        let listed = Set(summaries.map(\.peerId))
        for group in groups where !listed.contains(group.id) {
            summaries.append(ConversationSummary(peerId: group.id, lastMessage: nil, lastActivityAt: group.updatedAt, unreadCount: 0))
        }
        let prefs = (try? db.conversationPrefs()) ?? ConversationPrefs()
        pinnedPeerIds = prefs.pinned
        mutedPeerIds = prefs.muted
        // 置顶会话固定在最前，两组内各自按最近活跃排序
        conversations = summaries.sorted { lhs, rhs in
            let lhsPinned = pinnedPeerIds.contains(lhs.peerId)
            let rhsPinned = pinnedPeerIds.contains(rhs.peerId)
            if lhsPinned != rhsPinned { return lhsPinned }
            return lhs.lastActivityAt > rhs.lastActivityAt
        }
        drafts = (try? db.allDrafts()) ?? [:]
        contactRemarks = (try? db.contactRemarks()) ?? [:]
        contactTags = (try? db.contactTags()) ?? [:]
        favorites = (try? db.favorites()) ?? []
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
