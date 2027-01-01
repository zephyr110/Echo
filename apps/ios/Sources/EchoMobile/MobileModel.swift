import Foundation
import Observation
import UIKit
import EchoKit

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var engine: ChatEngine?
    private(set) var bootError: String?
    private(set) var isBooting = false
    private(set) var serverURLString: String
    /// 通知点按后待打开的会话；MainView 消费后清空
    var pendingPeerId: String?

    private var bootTask: Task<Void, Never>?
    private let notifications = NotificationPresenter()
    private var notificationsActivated = false

    var serverURL: URL {
        URL(string: serverURLString) ?? URL(string: "http://127.0.0.1:4000")!
    }

    var isLoggedIn: Bool { engine?.me != nil }

    static var dataDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Echo", isDirectory: true)
    }

    private init() {
        let saved = UserDefaults.standard.string(forKey: "serverURL")
        serverURLString = (saved?.isEmpty == false) ? saved! : "http://127.0.0.1:4000"
        pendingPeerId = DebugHooks.initialPeer
    }

    func boot() {
        guard !isBooting else { return }
        bootError = nil
        isBooting = true
        let previous = engine
        engine = nil
        let url = serverURL
        bootTask = Task { [weak self] in
            await previous?.shutdown()
            do {
                // iOS 沙箱内无法拉起本机 sidecar，服务器需外部可达（模拟器可直连宿主机 127.0.0.1）
                let config = ChatEngine.Config(serverURL: url, dataDir: Self.dataDir)
                let engine = try ChatEngine(config: config)
                guard !Task.isCancelled else { return }
                self?.activateNotificationsIfNeeded()
                engine.onIncomingMessage = { [weak self] message in
                    self?.presentIncoming(message)
                }
                self?.engine = engine
                _ = await engine.restoreSession()
            } catch {
                self?.bootError = error.localizedDescription
            }
            self?.isBooting = false
        }
    }

    func switchServer(_ urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), ChatEngine.Config.isAllowedServerURL(url) else { return }
        serverURLString = trimmed
        UserDefaults.standard.set(trimmed, forKey: "serverURL")
        boot()
    }

    func logout() async {
        Self.clearTemporaryAttachments()
        // 登出即清掉上一账号的通知（会话名/可选预览）与待打开会话，避免下个账号看到残留
        pendingPeerId = nil
        notifications.clearAll()
        await engine?.logout()
    }

    /// 通知点按 → 由 MainView 切到会话页并压入聊天
    func requestOpenConversation(_ peerId: String) {
        pendingPeerId = peerId
    }

    func activateNotificationsIfNeeded() {
        guard !notificationsActivated else { return }
        notifications.activate()
        notificationsActivated = true
    }

    private func presentIncoming(_ message: StoredMessage) {
        // 免打扰会话只落库不弹通知
        if engine?.isMuted(message.peerId) == true { return }
        let name: String
        if EchoProtocol.isGroupID(message.peerId) {
            // 群消息标题带「群名 · 发送者」，群还没同步到本地时退回通用称呼
            if let group = engine?.groups.first(where: { $0.id == message.peerId }) {
                let groupName = group.name.isEmpty ? "群聊" : group.name
                let sender = engine?.memberName(for: message.senderId ?? message.peerId) ?? ""
                name = sender.isEmpty ? groupName : "\(groupName) · \(sender)"
            } else {
                name = "群聊消息"
            }
        } else {
            let contacts = engine?.contacts ?? []
            name = contacts.first { $0.id == message.peerId }?.displayName ?? "新消息"
        }
        notifications.present(
            message,
            peerName: name,
            previewEnabled: UserDefaults.standard.bool(forKey: "notificationPreview")
        )
    }

    /// 附件预览与发送中转会落盘到临时目录，登出时清掉明文
    static func clearTemporaryAttachments() {
        let tmp = FileManager.default.temporaryDirectory
        for name in ["EchoAttachments", "EchoOutgoing"] {
            try? FileManager.default.removeItem(at: tmp.appendingPathComponent(name, isDirectory: true))
        }
    }
}
