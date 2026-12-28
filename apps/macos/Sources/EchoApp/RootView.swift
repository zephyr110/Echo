import SwiftUI
import AppKit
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
                }
            } else {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { model.boot() }
        .onChange(of: appearance, initial: true) { _, value in
            Self.applyAppearance(value)
        }
        .onChange(of: totalUnread, initial: true) { _, count in
            NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        }
    }

    private var totalUnread: Int {
        model.engine?.conversations.reduce(0) { $0 + $1.unreadCount } ?? 0
    }

    static func applyAppearance(_ value: String) {
        switch value {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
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
                    .frame(maxWidth: 360)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct MainView: View {
    let engine: ChatEngine

    var body: some View {
        NavigationSplitView {
            SidebarView(engine: engine)
                .navigationSplitViewColumnWidth(min: 260, ideal: 280, max: 320)
        } detail: {
            if let peerId = engine.activePeerID {
                ChatView(engine: engine, peerId: peerId)
            } else {
                ContentUnavailableView {
                    Label("选择会话", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("从左侧选择一个会话，或按 ⌘N 新建会话，开始端到端加密聊天。")
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }
}
