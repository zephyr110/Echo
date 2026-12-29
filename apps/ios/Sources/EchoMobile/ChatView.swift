import SwiftUI
import EchoKit

struct ChatView: View {
    let engine: ChatEngine
    let peerId: String

    @State private var showInfo = false
    @State private var errorText: String?
    @State private var didAutoSend = false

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
            MessageListView(engine: engine, peerId: peerId, messages: messages, isTyping: isTyping)
        }
        .background(Color(uiColor: .systemBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isBlocked {
                BlockedBar {
                    Task { try? await engine.unblock(userId: peerId) }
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
            }
        }
        .onAppear {
            engine.openConversation(peerId: peerId)
            if DebugHooks.openProfile { showInfo = true }
        }
        .onDisappear {
            if engine.activePeerID == peerId { engine.closeConversation() }
        }
        .task(id: peerId) {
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
