import SwiftUI
import EchoKit

struct ChatsView: View {
    let engine: ChatEngine
    var openMe: () -> Void = {}
    var openChat: (String) -> Void

    @State private var searchText = ""
    @State private var messageResults: [StoredMessage] = []
    @State private var showNewChat = false
    @State private var showAddFriend = false
    @State private var showCreateGroup = false
    @State private var showGroups = false
    @State private var didApplyDebugHook = false

    var body: some View {
        VStack(spacing: 0) {
            searchField
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .padding(.bottom, 8)
            List {
                if isSearching {
                    if !filteredConversations.isEmpty {
                        Section {
                            ForEach(filteredConversations) { summary in
                                conversationRow(summary)
                            }
                        } header: {
                            Text("会话").cardEdgeAligned()
                        }
                    }
                    if !messageResults.isEmpty {
                        Section {
                            ForEach(messageResults) { message in
                                Button {
                                    openChat(message.peerId)
                                } label: {
                                    MessageResultRow(
                                        message: message,
                                        peerName: resultName(for: message)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        } header: {
                            Text("消息").cardEdgeAligned()
                        }
                    }
                } else {
                    let pinned = filteredConversations.filter { engine.isPinned($0.peerId) }
                    let recent = filteredConversations.filter { !engine.isPinned($0.peerId) }
                    if !pinned.isEmpty {
                        Section {
                            ForEach(pinned) { summary in
                                conversationRow(summary)
                            }
                        } header: {
                            Text("置顶聊天").cardEdgeAligned()
                        }
                    }
                    if !recent.isEmpty {
                        Section {
                            ForEach(recent) { summary in
                                conversationRow(summary)
                            }
                        } header: {
                            Text("最近聊天").cardEdgeAligned()
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay {
                if filteredConversations.isEmpty && messageResults.isEmpty {
                    if isSearching {
                        ContentUnavailableView.search(text: searchText)
                    } else {
                        ContentUnavailableView {
                            Label("暂无会话", systemImage: "bubble.left.and.bubble.right")
                        } description: {
                            Text("点右上角加号新建会话、发起群聊或添加好友")
                        }
                    }
                }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("聊天")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showNewChat = true
                    } label: {
                        Label("新建会话", systemImage: "square.and.pencil")
                    }
                    Button {
                        showCreateGroup = true
                    } label: {
                        Label("发起群聊", systemImage: "person.3")
                    }
                    Button {
                        showAddFriend = true
                    } label: {
                        Label("添加好友", systemImage: "person.badge.plus")
                    }
                    Button {
                        showGroups = true
                    } label: {
                        // person.3.sequence 与「发起群聊」的 person.3 几乎一样，用「人 + 齿轮」表达群管理
                        Label("我的群聊", systemImage: "person.2.badge.gearshape")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                // 工具栏默认把图标染成 accent；参考图是主色图标，显式压回 primary
                .tint(.primary)
                .accessibilityLabel("新建")
                Button {
                    openMe()
                } label: {
                    AvatarView(name: engine.me?.displayName ?? "", id: engine.me?.id ?? "", avatar: engine.me?.avatar, size: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更多")
            }
        }
        .sheet(isPresented: $showNewChat) {
            NewChatSheet(engine: engine) { peerId in
                showNewChat = false
                openChat(peerId)
            }
        }
        .sheet(isPresented: $showAddFriend) {
            AddFriendSheet(engine: engine)
        }
        .sheet(isPresented: $showCreateGroup) {
            CreateGroupSheet(engine: engine) { group in
                showCreateGroup = false
                openChat(group.id)
            }
        }
        .navigationDestination(isPresented: $showGroups) {
            GroupListView(engine: engine) { groupId in
                showGroups = false
                openChat(groupId)
            }
        }
        .onAppear {
            guard !didApplyDebugHook else { return }
            didApplyDebugHook = true
            if DebugHooks.openCreateGroup { showCreateGroup = true }
            if DebugHooks.openGroups { showGroups = true }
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

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("搜索", text: $searchText)
                .font(Theme.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func conversationRow(_ summary: ConversationSummary) -> some View {
        let isGroup = EchoProtocol.isGroupID(summary.peerId)
        let group = isGroup ? engine.groups.first { $0.id == summary.peerId } : nil
        let last = summary.lastMessage
        let lastSender: String? = isGroup && last?.direction == .incoming
            ? engine.memberName(for: last?.senderId ?? summary.peerId)
            : nil
        return Button {
            openChat(summary.peerId)
        } label: {
            ConversationRow(
                summary: summary,
                name: engine.displayName(for: summary.peerId),
                avatar: peer(for: summary.peerId)?.avatar,
                online: peer(for: summary.peerId)?.online,
                isTyping: engine.typingPeers.contains(summary.peerId),
                draft: engine.drafts[summary.peerId],
                groupMembers: group?.members,
                lastSenderName: lastSender,
                pinned: engine.isPinned(summary.peerId),
                muted: engine.isMuted(summary.peerId)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            let pinned = engine.isPinned(summary.peerId)
            let muted = engine.isMuted(summary.peerId)
            Button {
                engine.setPinned(!pinned, for: summary.peerId)
            } label: {
                Label(pinned ? "取消置顶" : "置顶聊天", systemImage: pinned ? "pin.slash" : "pin")
            }
            Button {
                engine.setMuted(!muted, for: summary.peerId)
            } label: {
                Label(muted ? "取消消息免打扰" : "消息免打扰", systemImage: muted ? "bell" : "bell.slash")
            }
            if summary.unreadCount > 0 {
                Button {
                    Task { await engine.markRead(peerId: summary.peerId) }
                } label: {
                    Label("标为已读", systemImage: "checkmark.circle")
                }
            }
        }
    }

    /// 搜索结果里群消息带上发送者（「群名 · 发送者」），私聊不加
    private func resultName(for message: StoredMessage) -> String {
        let base = engine.displayName(for: message.peerId)
        guard EchoProtocol.isGroupID(message.peerId), message.direction == .incoming else { return base }
        return "\(base) · \(engine.memberName(for: message.senderId ?? message.peerId))"
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var filteredConversations: [ConversationSummary] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return engine.conversations }
        return engine.conversations.filter { summary in
            let peer = peer(for: summary.peerId)
            let name = engine.displayName(for: summary.peerId).lowercased()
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
    let name: String
    let avatar: String?
    let online: Bool?
    let isTyping: Bool
    let draft: String?
    /// 群聊时传成员列表，头像渲染成成员拼图；私聊为 nil
    var groupMembers: [UserPublic]? = nil
    /// 群聊 incoming 最后一条的发送者名，预览带「某某：」前缀
    var lastSenderName: String? = nil
    var pinned: Bool = false
    var muted: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            if let groupMembers {
                GroupAvatarView(members: groupMembers, size: 48)
            } else {
                AvatarView(name: name, id: summary.peerId, avatar: avatar, online: online, size: 48)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(name)
                        // 未读加粗、已读常规，扫视时能一眼分出待处理会话
                        .font(summary.unreadCount > 0 ? Theme.rowTitle : Theme.body)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if pinned {
                        Image(systemName: "pin.fill")
                            .font(Theme.meta)
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(45))
                            .accessibilityHidden(true)
                    }
                    Text(timestamp)
                        .font(Theme.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(previewText)
                        .font(Theme.preview)
                        .foregroundStyle(isTyping ? Color.accentColor : Color.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if muted {
                        Image(systemName: "bell.slash.fill")
                            .font(Theme.meta)
                            .foregroundStyle(.tertiary)
                            .accessibilityLabel("消息免打扰")
                    }
                    trailingStatus
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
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
        let prefix: String
        if last.direction == .outgoing {
            prefix = "我："
        } else if let lastSenderName {
            prefix = "\(lastSenderName)："
        } else {
            prefix = ""
        }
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
                    .font(Theme.meta)
                    .foregroundStyle(.secondary)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(Theme.secondary)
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
                    .font(Theme.listTitle)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(Theme.conversationTimestamp(message.createdAt))
                    .font(Theme.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Text(message.payload.preview)
                .font(Theme.secondary)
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
    @State private var showAddFriend = false
    @State private var showCreateGroup = false

    var body: some View {
        NavigationStack {
            Group {
                if engine.contacts.isEmpty {
                    ContentUnavailableView {
                        Label("还没有联系人", systemImage: "person.2")
                    } description: {
                        Text("先添加好友，再开始加密聊天。")
                    } actions: {
                        Button("添加好友") {
                            showAddFriend = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        Button {
                            showCreateGroup = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "person.3.fill")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 44)
                                    .background(Color.green, in: RoundedRectangle(cornerRadius: AvatarView.cornerRadius(for: 44), style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("发起群聊")
                                        .font(Theme.rowTitle)
                                        .foregroundStyle(.primary)
                                    Text("选择联系人创建一个群聊")
                                        .font(Theme.secondary)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        ForEach(engine.contacts) { contact in
                            Button {
                                onSelect(contact.id)
                            } label: {
                                HStack(spacing: 12) {
                                    AvatarView(name: contact.displayName, id: contact.id, avatar: contact.avatar, online: contact.online, size: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(engine.displayName(for: contact.id))
                                            .font(Theme.rowTitle)
                                            .foregroundStyle(.primary)
                                        Text("@\(contact.username)")
                                            .font(Theme.secondary)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("新建会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .sheet(isPresented: $showAddFriend) {
                AddFriendSheet(engine: engine)
            }
            .sheet(isPresented: $showCreateGroup) {
                CreateGroupSheet(engine: engine) { group in
                    onSelect(group.id)
                }
            }
        }
    }
}
