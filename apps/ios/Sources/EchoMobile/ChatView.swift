import SwiftUI
import EchoKit

struct ChatView: View {
    let engine: ChatEngine
    let peerId: String

    @State private var showInfo = false
    @State private var errorText: String?
    @State private var didAutoSend = false
    @State private var isVisible = false
    @Environment(\.scenePhase) private var scenePhase

    private var peer: UserPublic? {
        engine.contacts.first { $0.id == peerId }
    }

    private var messages: [StoredMessage] {
        engine.messagesByPeer[peerId] ?? []
    }

    private var isTyping: Bool {
        engine.typingPeers.contains(peerId)
    }

    private var isBlocked: Bool {
        engine.blockedUserIds.contains(peerId)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let warning = engine.identityWarnings[peerId] {
                IdentityWarningBanner(
                    text: warning,
                    onReview: { showInfo = true },
                    onDismiss: { engine.acknowledgeIdentityWarning(peerId: peerId) }
                )
            }
            if let errorText {
                AttachmentErrorBanner(text: errorText) { self.errorText = nil }
            }
            MessageListView(engine: engine, peerId: peerId, messages: messages, isTyping: isTyping) { errorText = $0 }
        }
        .background(Color(uiColor: .systemBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isBlocked {
                BlockedBar {
                    Task { @MainActor in
                        do {
                            try await engine.unblock(userId: peerId)
                        } catch {
                            errorText = error.localizedDescription
                        }
                    }
                }
            } else {
                ComposerView(engine: engine, peerId: peerId)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button {
                    showInfo = true
                } label: {
                    VStack(spacing: 0) {
                        Text(peer?.displayName ?? "会话")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                        HStack(spacing: 3) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8))
                            Text(subtitle)
                                .font(.system(size: 11))
                        }
                        .foregroundStyle(isTyping ? Color.accentColor : Color.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(peer?.displayName ?? "会话")，\(subtitle)，点按查看资料与安全码")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showInfo = true
                } label: {
                    Image(systemName: "person.circle")
                }
                .accessibilityLabel("联系人资料与安全码")
            }
        }
        .sheet(isPresented: $showInfo) {
            if let peer {
                ContactProfileView(engine: engine, contact: peer)
            } else {
                // 已不是联系人（被删好友/对方移除）：给可关闭的说明页，别弹空白 sheet
                NavigationStack {
                    ContentUnavailableView(
                        "联系人不存在",
                        systemImage: "person.slash",
                        description: Text("对方可能已解除联系人关系")
                    )
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭") { showInfo = false }
                        }
                    }
                }
            }
        }
        .onAppear {
            isVisible = true
            engine.openConversation(peerId: peerId)
            if DebugHooks.openProfile { showInfo = true }
        }
        .onDisappear {
            isVisible = false
            if engine.activePeerID == peerId { engine.closeConversation() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                // 回前台且会话仍在屏上：恢复 activePeerID 并补记已读
                guard isVisible else { return }
                engine.openConversation(peerId: peerId)
                Task { await engine.markRead(peerId: peerId) }
            } else if engine.activePeerID == peerId {
                // 进后台/失活立即退出当前会话：iOS 切后台不触发 onDisappear，否则后台仍在自动已读
                engine.closeConversation()
            }
        }
        .task(id: peerId) {
            // peerId 变化（同层级替换导航路径复用本视图）时同步 activePeerID 并重载消息
            engine.openConversation(peerId: peerId)
            errorText = nil
            await engine.markRead(peerId: peerId)
            if !didAutoSend, let text = DebugHooks.autoSendText {
                didAutoSend = true
                _ = try? await engine.sendText(text, to: peerId)
            }
        }
    }

    private var subtitle: String {
        if isTyping { return "正在输入…" }
        return peer?.online == true ? "在线 · 端到端加密" : "端到端加密"
    }
}

private struct IdentityWarningBanner: View {
    let text: String
    let onReview: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.shield.fill")
                Text(text)
                    .font(.footnote)
                Spacer(minLength: 4)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("查看安全码", action: onReview)
                Button("知道了", action: onDismiss)
            }
            .font(.footnote)
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .foregroundStyle(.red)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.1))
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct AttachmentErrorBanner: View {
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(text)
                .font(.footnote)
                .lineLimit(2)
            Spacer()
            Button("好", action: onDismiss)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .foregroundStyle(.red)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.1))
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct BlockedBar: View {
    let onUnblock: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill")
                .foregroundStyle(.secondary)
            Text("已屏蔽，解除后可继续发送消息")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
            Button("解除屏蔽", action: onUnblock)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
