import SwiftUI
import EchoKit

enum MainTab: Hashable {
    case chats, contacts, files, me
}

struct MainView: View {
    let engine: ChatEngine

    @State private var model = AppModel.shared
    @State private var tab: MainTab = DebugHooks.initialTab ?? .chats
    @State private var chatsPath: [String] = []
    @State private var contactsPath: [String] = []
    @State private var filesPath: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            if engine.phase == .reconnecting || engine.phase == .connecting {
                ConnectionBanner(engine: engine)
            }
            TabView(selection: $tab) {
                NavigationStack(path: $chatsPath) {
                    ChatsView(engine: engine) { chatsPath.append($0) }
                        .navigationDestination(for: String.self) { peerId in
                            ChatView(engine: engine, peerId: peerId)
                        }
                }
                .tabItem { Label("会话", systemImage: "bubble.left.and.bubble.right") }
                .badge(unreadTotal)
                .tag(MainTab.chats)

                NavigationStack(path: $contactsPath) {
                    ContactsView(engine: engine) { contactsPath.append($0) }
                        .navigationDestination(for: String.self) { peerId in
                            ChatView(engine: engine, peerId: peerId)
                        }
                }
                .tabItem { Label("联系人", systemImage: "person.2") }
                .tag(MainTab.contacts)

                NavigationStack(path: $filesPath) {
                    FilesView(engine: engine) { filesPath.append($0) }
                        .navigationDestination(for: String.self) { peerId in
                            ChatView(engine: engine, peerId: peerId)
                        }
                }
                .tabItem { Label("文件", systemImage: "folder") }
                .tag(MainTab.files)

                NavigationStack {
                    MeView(engine: engine)
                }
                .tabItem { Label("我", systemImage: "person.crop.circle") }
                .tag(MainTab.me)
            }
        }
        .onChange(of: model.pendingPeerId, initial: true) { _, peerId in
            guard let peerId else { return }
            tab = .chats
            chatsPath = [peerId]
            model.pendingPeerId = nil
        }
    }

    private var unreadTotal: Int {
        engine.conversations.reduce(0) { $0 + $1.unreadCount }
    }
}

/// 顶部连接状态条：断线 / 重连中提示，离线期间发送的消息会自动排队
struct ConnectionBanner: View {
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
                    .font(.footnote.weight(.medium))
                if engine.phase == .reconnecting, let error = engine.lastError {
                    Text(error)
                        .font(.caption2)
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
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }

    private var title: String {
        engine.phase == .connecting ? "正在连接服务器…" : "连接已断开，正在重新连接…"
    }
}
