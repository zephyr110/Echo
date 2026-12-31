import SwiftUI
import EchoKit

struct ChatView: View {
    let engine: ChatEngine
    let peerId: String

    @State private var showInfo = false
    @State private var errorText: String?
    @State private var didAutoSend = false
    @State private var forwardPreviewTarget: StoredMessage?
    @State private var isVisible = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    private var isGroup: Bool {
        EchoProtocol.isGroupID(peerId)
    }

    private var group: GroupDto? {
        isGroup ? engine.groups.first { $0.id == peerId } : nil
    }

    private var peer: UserPublic? {
        engine.contacts.first { $0.id == peerId }
    }

    private var messages: [StoredMessage] {
        engine.messagesByPeer[peerId] ?? []
    }

    private var isTyping: Bool {
        !isGroup && engine.typingPeers.contains(peerId)
    }

    private var isBlocked: Bool {
        !isGroup && engine.blockedUserIds.contains(peerId)
    }

    /// 私聊标题用备注优先的显示名，已不是联系人时退回「会话」；群聊标题带人数（参考图「群名 (32)」）
    private var titleName: String {
        if isGroup {
            let name = engine.displayName(for: peerId)
            return group.map { "\(name) (\($0.members.count))" } ?? name
        }
        return peer == nil ? "会话" : engine.displayName(for: peerId)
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
                    HStack(spacing: 8) {
                        // 不展示在线/离线状态，导航栏头像也不叠绿点；群聊用成员拼图头像
                        if isGroup {
                            GroupAvatarView(members: group?.members ?? [], size: 36)
                        } else {
                            AvatarView(name: peer?.displayName ?? "会话", id: peerId, avatar: peer?.avatar, online: nil, size: 36)
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            Text(titleName)
                                .font(Theme.rowTitle)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if isTyping {
                                Text("正在输入…")
                                    .font(Theme.meta)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(titleName)\(isTyping ? "，正在输入…" : "")，\(isGroup ? "点按查看群聊资料" : "点按查看资料与安全码")")
            }
        }
        .sheet(isPresented: $showInfo) {
            if isGroup {
                GroupProfileView(engine: engine, groupId: peerId)
            } else if let peer {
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
        .sheet(item: $forwardPreviewTarget) { message in
            ForwardSheet(engine: engine, message: message)
        }
        .onChange(of: engine.groups) { _, _ in
            // 退群或被移出后本地群已清掉：自动退回上一页，避免停在已不存在的群会话
            if isGroup, group == nil { dismiss() }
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
            if DebugHooks.openForward, let last = messages.last {
                try? await Task.sleep(nanoseconds: 500_000_000)
                forwardPreviewTarget = last
            }
        }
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
                    .font(Theme.secondary)
                Spacer(minLength: 4)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("查看安全码", action: onReview)
                Button("知道了", action: onDismiss)
            }
            .font(Theme.secondary)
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
                .font(Theme.secondary)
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
                .font(Theme.secondary)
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
