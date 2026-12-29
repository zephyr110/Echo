import SwiftUI
import AppKit
import Combine
import EchoKit

enum SidebarTab: String, CaseIterable, Identifiable {
    case chats, contacts, files

    var id: String { rawValue }
    var title: String {
        switch self {
        case .chats: return "会话"
        case .contacts: return "联系人"
        case .files: return "文件"
        }
    }
}

struct SidebarView: View {
    let engine: ChatEngine

    @Environment(\.openSettings) private var openSettings
    @State private var tab: SidebarTab = .chats
    @State private var searchText = ""
    @State private var messageResults: [StoredMessage] = []
    @State private var showNewChat = false
    @State private var showProfile = false
    @State private var showLogoutConfirm = false
    @State private var footerHovering = false
    @State private var focusSearchOnAppear = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Picker("分区", selection: $tab) {
                ForEach(SidebarTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.large)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            switch tab {
            case .chats:
                searchField
                chatsList
            case .contacts:
                ContactsView(engine: engine) { peerId in openChat(peerId) }
            case .files:
                FilesView(engine: engine) { peerId in openChat(peerId) }
            }
        }
        .safeAreaInset(edge: .bottom) { userFooter }
        .navigationTitle("Echo")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showNewChat = true
                } label: {
                    Label("新建会话", systemImage: "square.and.pencil")
                }
                .help("新建会话（⌘N）")
            }
        }
        .sheet(isPresented: $showNewChat) {
            NewChatSheet(engine: engine) { peerId in
                showNewChat = false
                openChat(peerId)
            }
        }
        .sheet(isPresented: $showProfile) {
            ProfileView(engine: engine, mode: .selfProfile)
        }
        .onReceive(NotificationCenter.default.publisher(for: .echoNewChat)) { _ in
            showNewChat = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .echoAddContact)) { _ in
            tab = .contacts
        }
        .onReceive(NotificationCenter.default.publisher(for: .echoFocusSearch)) { _ in
            // 从其他分区切回会话时搜索框才在树上，挂载后再聚焦
            if tab == .chats {
                searchFocused = true
            } else {
                tab = .chats
                focusSearchOnAppear = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .echoSelectTab)) { note in
            if let selected = note.object as? SidebarTab {
                tab = selected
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

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            TextField("搜索", text: $searchText)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .focused($searchFocused)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                        .frame(width: 18, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(Theme.fillSubtle, in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                .strokeBorder(searchFocused ? Color.accentColor : .clear, lineWidth: 1.5)
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .onAppear {
            if focusSearchOnAppear {
                focusSearchOnAppear = false
                searchFocused = true
            }
        }
    }

    private var chatsList: some View {
        List(selection: selection) {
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
                            MessageResultRow(
                                message: message,
                                peerName: peer(for: message.peerId)?.displayName ?? String(message.peerId.prefix(8)),
                                onOpen: { openChat(message.peerId) }
                            )
                        }
                    }
                }
            } else {
                ForEach(filteredConversations) { summary in
                    conversationRow(summary)
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if filteredConversations.isEmpty && messageResults.isEmpty {
                if isSearching {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    ContentUnavailableView {
                        Label("暂无会话", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        Text("按 ⌘N 新建会话")
                    }
                }
            }
        }
    }

    private func conversationRow(_ summary: ConversationSummary) -> some View {
        ConversationRow(
            summary: summary,
            peer: peer(for: summary.peerId),
            isTyping: engine.typingPeers.contains(summary.peerId),
            draft: engine.drafts[summary.peerId]
        )
        .tag(summary.peerId)
    }

    private var selection: Binding<String?> {
        Binding(
            get: { engine.activePeerID },
            set: { value in
                if let value { engine.openConversation(peerId: value) }
            }
        )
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

    private func openChat(_ peerId: String) {
        tab = .chats
        engine.openConversation(peerId: peerId)
    }

    /// 账户页脚：整行是唯一的账户菜单入口（资料/设置/退出登录），不再并排一个圆形 ⋯ 按钮
    private var userFooter: some View {
        Menu {
            Button("编辑资料…") { showProfile = true }
            Button("设置…") {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
            Divider()
            Button("退出登录…", role: .destructive) { showLogoutConfirm = true }
        } label: {
            HStack(spacing: 8) {
                AvatarView(
                    name: engine.me?.displayName ?? "",
                    id: engine.me?.id ?? "",
                    online: engine.phase == .synced,
                    size: 28
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text(engine.me?.displayName ?? "未登录")
                        .font(Theme.bodyMedium)
                        .lineLimit(1)
                    Text(connectionLabel)
                        .font(Theme.caption)
                        .foregroundStyle(engine.phase == .reconnecting ? Color.orange : Color.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .opacity(footerHovering ? 1 : 0.55)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous))
            .background(
                footerHovering ? Theme.fillHover : Color.clear,
                in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { footerHovering = $0 }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
        .help("账户菜单")
        .accessibilityLabel("账户 \(engine.me?.displayName ?? "")，\(connectionLabel)")
        .confirmationDialog("退出当前账号？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                Task { await AppModel.shared.logout() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机的消息与本地缓存将被清除；加密身份保留在本机，重新登录后安全码不变。")
        }
    }

    private var connectionLabel: String {
        switch engine.phase {
        case .loggedOut: return "未登录"
        case .connecting: return "正在连接…"
        case .synced: return "在线"
        case .reconnecting: return "重新连接中…"
        }
    }
}

private struct ConversationRow: View {
    let summary: ConversationSummary
    let peer: UserPublic?
    let isTyping: Bool
    let draft: String?

    var body: some View {
        HStack(spacing: 10) {
            AvatarView(name: displayName, id: summary.peerId, online: peer?.online, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(displayName)
                        // 未读加粗、已读常规，扫视时能一眼分出待处理会话
                        .font(summary.unreadCount > 0 ? Theme.bodyEmphasis : Theme.bodyMedium)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(timestamp)
                        .font(Theme.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(previewText)
                        .font(Theme.secondary)
                        .foregroundStyle(isTyping ? Color.accentColor : Color.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    trailingStatus
                }
            }
        }
        .padding(.vertical, 8)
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
                    .font(Theme.micro)
                    .foregroundStyle(.secondary)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(Theme.caption)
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
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(peerName)
                    .font(Theme.bodyMedium)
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
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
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
        VStack(spacing: 0) {
            HStack {
                Text("新建会话")
                    .font(Theme.bodyEmphasis)
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            if engine.contacts.isEmpty {
                ContentUnavailableView {
                    Label("还没有联系人", systemImage: "person.2")
                } description: {
                    Text("先到「联系人」搜索用户名并添加。")
                }
                .frame(height: 280)
            } else {
                List(engine.contacts) { contact in
                    Button {
                        onSelect(contact.id)
                    } label: {
                        HStack(spacing: 10) {
                            AvatarView(name: contact.displayName, id: contact.id, online: contact.online, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(contact.displayName)
                                    .font(Theme.bodyMedium)
                                Text("@\(contact.username)")
                                    .font(Theme.secondary)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.inset)
                .frame(height: 300)
            }
        }
        .frame(width: 340)
    }
}
