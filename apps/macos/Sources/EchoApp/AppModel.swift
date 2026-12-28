import Foundation
import AppKit
import Observation
import EchoKit

extension Notification.Name {
    static let echoNewChat = Notification.Name("echo.newChat")
    static let echoAddContact = Notification.Name("echo.addContact")
    static let echoFocusSearch = Notification.Name("echo.focusSearch")
    static let echoSelectTab = Notification.Name("echo.selectTab")
    static let echoOpenConversation = Notification.Name("echo.openConversation")
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var engine: ChatEngine?
    private(set) var bootError: String?
    private(set) var isBooting = false
    private(set) var serverURLString: String

    private var bootTask: Task<Void, Never>?
    private var sidecarProcess: Process?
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
                let config = ChatEngine.Config(serverURL: url, dataDir: Self.dataDir)
                let engine = try ChatEngine(config: config)
                if Self.isLocal(url) {
                    let api = APIClient(baseURL: url)
                    let sidecar = Sidecar(
                        binaryURL: Self.sidecarBinary,
                        dataDir: Self.dataDir.appendingPathComponent("server", isDirectory: true),
                        bind: "127.0.0.1:\(url.port ?? 4000)"
                    )
                    let process = await sidecar.ensureRunning(api: api)
                    self?.sidecarProcess = process
                }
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
        await engine?.logout()
    }

    func openConversation(_ peerId: String) {
        NSApp.activate(ignoringOtherApps: true)
        engine?.openConversation(peerId: peerId)
    }

    private func activateNotificationsIfNeeded() {
        guard !notificationsActivated else { return }
        notifications.activate()
        notificationsActivated = true
    }

    /// 退出时只终止本进程拉起的 sidecar，外部已在运行的服务器不动。
    func stopSidecar() {
        sidecarProcess?.terminate()
        sidecarProcess = nil
    }

    private func presentIncoming(_ message: StoredMessage) {
        let contacts = engine?.contacts ?? []
        let name = contacts.first { $0.id == message.peerId }?.displayName ?? "新消息"
        notifications.present(
            message,
            peerName: name,
            previewEnabled: UserDefaults.standard.bool(forKey: "notificationPreview")
        )
    }

    /// 打开附件时落盘的明文临时目录，登出时清掉
    static func clearTemporaryAttachments() {
        try? FileManager.default.removeItem(
            at: FileManager.default.temporaryDirectory.appendingPathComponent("EchoAttachments", isDirectory: true)
        )
    }

    static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    static var sidecarBinary: URL {
        if let override = ProcessInfo.processInfo.environment["ECHO_SERVER_BIN"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        if let bundled = Bundle.main.url(forAuxiliaryExecutable: "echo-server") {
            return bundled
        }
        let beside = Bundle.main.bundleURL.appendingPathComponent("echo-server")
        if FileManager.default.isExecutableFile(atPath: beside.path) { return beside }
        // 开发态：apps/macos/Sources/EchoApp/AppModel.swift → 仓库根 target/debug/echo-server
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("target/debug/echo-server")
    }
}
