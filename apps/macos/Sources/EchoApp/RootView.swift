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
                    ConnectingView()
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
    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("正在连接服务器…")
                .font(.callout)
                .foregroundStyle(.secondary)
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
        .onChange(of: totalUnread, initial: true) { _, count in
            NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        }
    }

    private var totalUnread: Int {
        engine.conversations.reduce(0) { $0 + $1.unreadCount }
    }
}
