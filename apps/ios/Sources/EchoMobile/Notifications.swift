import UIKit
@preconcurrency import UserNotifications
import EchoKit

/// 后台时的本地通知（非 APNs 远程推送）；应用在前台时不弹，避免重复打扰。
@MainActor
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    private let available = Bundle.main.bundleIdentifier != nil

    func activate() {
        guard available else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func present(_ message: StoredMessage, peerName: String, previewEnabled: Bool) {
        guard available else { return }
        // 前台不投递（避免重复打扰），但首次收到消息仍要申请授权：iOS 只在非前台弹授权会被这里永远跳过
        let deliverNow = UIApplication.shared.applicationState != .active
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            let presenter = self
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                guard deliverNow else { return }
                Task { @MainActor in presenter?.deliver(message, peerName: peerName, previewEnabled: previewEnabled) }
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                    guard granted, deliverNow else { return }
                    Task { @MainActor in presenter?.deliver(message, peerName: peerName, previewEnabled: previewEnabled) }
                }
            default:
                break
            }
        }
    }

    /// 登出时清掉上一账号的通知（含会话名/可选预览）并清零角标
    func clearAll() {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        center.removeAllPendingNotificationRequests()
        Task { @MainActor in try? await center.setBadgeCount(0) }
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
            AppModel.shared.requestOpenConversation(peerId)
        }
    }
}
