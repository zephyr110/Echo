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
                .font(Theme.secondary)
                .foregroundStyle(.secondary)
            if let error = engine.lastError {
                Text(error)
                    .font(Theme.caption)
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
            VStack(spacing: 0) {
                if engine.phase == .reconnecting || engine.phase == .connecting {
                    ConnectionBanner(engine: engine)
                }
                if let peerId = engine.activePeerID {
                    ChatView(engine: engine, peerId: peerId)
                } else {
                    ContentUnavailableView {
                        Label("选择会话", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        Text("从左侧选择一个会话，或新建会话开始聊天。")
                    } actions: {
                        Button("新建会话") {
                            NotificationCenter.default.post(name: .echoNewChat, object: nil)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }
}

/// 顶部连接状态条：断线 / 重连中提示，离线期间发送的消息会自动排队
private struct ConnectionBanner: View {
    let engine: ChatEngine

    var body: some View {
        HStack(spacing: 8) {
            if engine.phase == .connecting {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(Theme.secondaryMedium)
                if engine.phase == .reconnecting, let error = engine.lastError {
                    Text(error)
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if engine.phase == .reconnecting {
                Button("立即重试") {
                    Task { await engine.retryConnection() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isStaticText)
    }

    private var title: String {
        engine.phase == .connecting ? "正在连接服务器…" : "连接已断开，正在重新连接…"
    }
}
