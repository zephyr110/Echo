import SwiftUI
import UserNotifications
import EchoKit

struct RootView: View {
    @State private var model = AppModel.shared
    @AppStorage("appearance") private var appearance = "system"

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
                .font(.callout)
                .foregroundStyle(.secondary)
            if let error = engine.lastError {
                Text(error)
                    .font(.caption)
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
