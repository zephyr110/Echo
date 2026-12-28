import AppKit
@preconcurrency import UserNotifications
import EchoKit

/// 窗口非激活时的本地通知；非 .app 包（如 `swift run`）没有 bundle id，跳过以免 UNUserNotificationCenter 崩溃。
@MainActor
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    private let available = Bundle.main.bundleIdentifier != nil

    func activate() {
        guard available else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func present(_ message: StoredMessage, peerName: String, previewEnabled: Bool) {
        guard available, !NSApp.isActive else { return }
        let center = UNUserNotificationCenter.current()
        // 首次需要通知时才申请授权，不在启动时弹窗
        center.getNotificationSettings { [weak self] settings in
            let presenter = self
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                Task { @MainActor in presenter?.deliver(message, peerName: peerName, previewEnabled: previewEnabled) }
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                    guard granted else { return }
                    Task { @MainActor in presenter?.deliver(message, peerName: peerName, previewEnabled: previewEnabled) }
                }
            default:
                break
            }
        }
    }

    private func deliver(_ message: StoredMessage, peerName: String, previewEnabled: Bool) {
        let content = UNMutableNotificationContent()
        content.title = peerName
        content.body = previewEnabled ? message.payload.preview : "新消息"
        content.sound = .default
        content.userInfo = ["peer_id": message.peerId]
        let request = UNNotificationRequest(identifier: message.clientMsgId, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// 点按通知直接打开对应会话
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let peerId = response.notification.request.content.userInfo["peer_id"] as? String else { return }
        await MainActor.run {
            AppModel.shared.openConversation(peerId)
        }
    }
}
