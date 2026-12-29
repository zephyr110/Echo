import SwiftUI
import EchoKit

struct ChatsView: View {
    let engine: ChatEngine
    var openChat: (String) -> Void

    @State private var searchText = ""
    @State private var messageResults: [StoredMessage] = []
    @State private var showNewChat = false

    var body: some View {
        List {
            if isSearching {
                if !filteredConversations.isEmpty {
                    Section("会话") {
                        ForEach(filteredConversations) { summary in
                            conversationRow(summary)
                        }
                    }
                }
                if !messageResults.isEmpty {
                    Section("消息") {
                        ForEach(messageResults) { message in
                            Button {
                                openChat(message.peerId)
                            } label: {
                                MessageResultRow(
                                    message: message,
                                    peerName: peer(for: message.peerId)?.displayName ?? String(message.peerId.prefix(8))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                ForEach(filteredConversations) { summary in
                    conversationRow(summary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Echo")
        .searchable(text: $searchText, prompt: "搜索")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showNewChat = true
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("新建会话")
            }
        }
        .overlay {
            if filteredConversations.isEmpty && messageResults.isEmpty {
                if isSearching {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    ContentUnavailableView {
                        Label("暂无会话", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        Text("点右上角新建会话")
                    }
                }
            }
        }
        .sheet(isPresented: $showNewChat) {
            NewChatSheet(engine: engine) { peerId in
                showNewChat = false
                openChat(peerId)
            }
        }
        .task(id: searchText) {
            let query = searchText.trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty else {
                messageResults = []
                return
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            messageResults = Array(engine.searchMessages(query).prefix(30))
        }
    }

    private func conversationRow(_ summary: ConversationSummary) -> some View {
        Button {
            openChat(summary.peerId)
        } label: {
            ConversationRow(
                summary: summary,
                peer: peer(for: summary.peerId),
                isTyping: engine.typingPeers.contains(summary.peerId),
                draft: engine.drafts[summary.peerId]
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var filteredConversations: [ConversationSummary] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return engine.conversations }
        return engine.conversations.filter { summary in
            let peer = peer(for: summary.peerId)
            let name = peer?.displayName.lowercased() ?? ""
            let username = peer?.username.lowercased() ?? ""
            let preview = summary.lastMessage?.payload.preview.lowercased() ?? ""
            return name.contains(query) || username.contains(query) || preview.contains(query)
        }
    }

    private func peer(for id: String) -> UserPublic? {
        engine.contacts.first { $0.id == id }
    }
}

private struct ConversationRow: View {
    let summary: ConversationSummary
    let peer: UserPublic?
    let isTyping: Bool
    let draft: String?

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(name: displayName, id: summary.peerId, online: peer?.online, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(displayName)
                        // 未读加粗、已读常规，扫视时能一眼分出待处理会话
                        .font(.system(size: 16, weight: summary.unreadCount > 0 ? .semibold : .regular))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(timestamp)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(previewText)
                        .font(.system(size: 14))
                        .foregroundStyle(isTyping ? Color.accentColor : Color.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    trailingStatus
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var displayName: String {
        peer?.displayName ?? String(summary.peerId.prefix(8))
    }

    private var timestamp: String {
        let millis = summary.lastMessage?.createdAt ?? summary.lastActivityAt
        return millis > 0 ? Theme.conversationTimestamp(millis) : ""
    }

    private var previewText: String {
        if isTyping { return "正在输入…" }
        if let draft, !draft.isEmpty {
            return "草稿：" + draft.replacingOccurrences(of: "\n", with: " ")
        }
        guard let last = summary.lastMessage else { return "暂无消息" }
        let prefix = last.direction == .outgoing ? "我：" : ""
        return prefix + last.payload.preview
    }

    @ViewBuilder
    private var trailingStatus: some View {
        if summary.unreadCount > 0 {
            UnreadBadge(count: summary.unreadCount)
        } else if let last = summary.lastMessage, last.direction == .outgoing {
            switch last.status {
            case .pending:
                Image(systemName: "clock")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
            default:
                EmptyView()
            }
        }
    }
}

private struct MessageResultRow: View {
    let message: StoredMessage
    let peerName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(peerName)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(Theme.conversationTimestamp(message.createdAt))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Text(message.payload.preview)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(peerName)：\(message.payload.preview)")
        .accessibilityAddTraits(.isButton)
    }
}

struct NewChatSheet: View {
    let engine: ChatEngine
    var onSelect: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if engine.contacts.isEmpty {
                    ContentUnavailableView {
                        Label("还没有联系人", systemImage: "person.2")
                    } description: {
                        Text("先到「联系人」搜索用户名并添加。")
                    }
                } else {
                    List(engine.contacts) { contact in
                        Button {
                            onSelect(contact.id)
                        } label: {
                            HStack(spacing: 10) {
                                AvatarView(name: contact.displayName, id: contact.id, online: contact.online, size: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(contact.displayName)
                                        .font(.system(size: 15, weight: .medium))
                                    Text("@\(contact.username)")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("新建会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
