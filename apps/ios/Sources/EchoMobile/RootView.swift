import SwiftUI
import UserNotifications
import EchoKit

struct RootView: View {
    @State private var model = AppModel.shared
    @AppStorage("appearance") private var appearance = "system"
    @Environment(\.scenePhase) private var scenePhase
    /// 只有真正进过后台再回前台才强制重连（控制中心等 .inactive 过渡不算）
    @State private var wasBackgrounded = false

    var body: some View {
        Group {
            if let engine = model.engine {
                if engine.me != nil {
                    MainView(engine: engine)
                } else if engine.phase == .loggedOut {
                    LoginView(engine: engine)
                } else {
                    ConnectingView(engine: engine)
                }
            } else if let error = model.bootError {
                ContentUnavailableView {
                    Label("无法启动 Echo", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") { model.boot() }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView()
                    .controlSize(.large)
            }
        }
        .task { model.boot() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                wasBackgrounded = true
            case .active:
                guard wasBackgrounded else { break }
                wasBackgrounded = false
                // 回前台：后台期间 socket 可能已半开/被挂起，强制重连并补拉离线消息
                if let engine = model.engine, engine.me != nil {
                    Task { await engine.retryConnection() }
                }
            default:
                break
            }
        }
        .preferredColorScheme(preferredScheme)
        .onChange(of: totalUnread, initial: true) { _, count in
            Task { try? await UNUserNotificationCenter.current().setBadgeCount(count) }
        }
    }

    private var totalUnread: Int {
        model.engine?.conversations.reduce(0) { $0 + $1.unreadCount } ?? 0
    }

    private var preferredScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}

struct ConnectingView: View {
    let engine: ChatEngine

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("正在连接服务器…")
                .font(Theme.listBody)
                .foregroundStyle(.secondary)
            if let error = engine.lastError {
                Text(error)
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            HStack(spacing: 10) {
                Button("重试") {
                    Task { await engine.retryConnection() }
                }
                .buttonStyle(.borderedProminent)
                Button("退出登录") {
                    Task { await AppModel.shared.logout() }
                }
                .buttonStyle(.bordered)
            }
        }
    }
}
