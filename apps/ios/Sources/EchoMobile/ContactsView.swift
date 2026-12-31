import SwiftUI
import EchoKit

/// 联系人页：顶部入口卡（添加好友 / 标签 / 我的名片 / 屏蔽名单）+ 常用联系人 + 分组（标签）+ 联系人列表
struct ContactsView: View {
    let engine: ChatEngine
    var openChat: (String) -> Void

    @State private var showAddFriend = false
    @State private var showTagManager = false
    @State private var showMyCard = false
    @State private var showBlocked = false
    @State private var openedTag: TagTarget?
    @State private var remarkTarget: UserPublic?
    @State private var tagTarget: UserPublic?
    @State private var errorText: String?
    @State private var didApplyDebugHook = false

    var body: some View {
        List {
            if let errorText {
                Text(errorText)
                    .font(Theme.caption)
                    .foregroundStyle(.red)
            }

            Section {
                HStack(alignment: .top, spacing: 10) {
                    ActionCard(title: "添加好友", subtitle: "按用户名搜索", systemImage: "person.badge.plus", tint: .green) {
                        showAddFriend = true
                    }
                    ActionCard(title: "标签", subtitle: "分组管理", systemImage: "tag.fill", tint: .orange) {
                        showTagManager = true
                    }
                    ActionCard(title: "我的名片", subtitle: "分享用户名", systemImage: "person.text.rectangle", tint: .blue) {
                        showMyCard = true
                    }
                    ActionCard(title: "屏蔽名单", subtitle: "已屏蔽的人", systemImage: "hand.raised.fill", tint: .red) {
                        showBlocked = true
                    }
                }
                // 行内容贴齐分组卡左右边缘（默认 16pt 内边距会比下面的列表卡多缩进一截）
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            if engine.contacts.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "person.2")
                            .font(.system(size: 32, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text("暂无联系人")
                            .font(Theme.heading)
                            .foregroundStyle(.secondary)
                        Text("搜索用户名添加好友，开始加密聊天")
                            .font(Theme.secondary)
                            .foregroundStyle(.secondary)
                        Button {
                            showAddFriend = true
                        } label: {
                            Label("添加好友", systemImage: "person.badge.plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else {
                if !frequentContacts.isEmpty {
                    Section {
                        ForEach(frequentContacts) { contact in
                            frequentRow(contact)
                        }
                    } header: {
                        Text("常用联系人").cardEdgeAligned()
                    }
                }

                if !engine.tagCounts.isEmpty {
                    Section {
                        ForEach(engine.tagCounts, id: \.name) { tag in
                            Button {
                                openedTag = TagTarget(name: tag.name)
                            } label: {
                                groupRow(tag)
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        HStack {
                            Text("分组")
                            Spacer()
                            Button("管理") {
                                showTagManager = true
                            }
                            .font(Theme.captionMedium)
                            .foregroundStyle(.secondary)
                            .buttonStyle(.borderless)
                        }
                        .cardEdgeAligned()
                        .padding(.trailing, -20)
                    }
                }

                Section {
                    ForEach(engine.contacts) { contact in
                        contactRow(contact)
                    }
                } header: {
                    Text("联系人（\(engine.contacts.count)）").cardEdgeAligned()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("联系人")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddFriend = true
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .tint(.primary)
                .accessibilityLabel("搜索并添加好友")
            }
        }
        .sheet(isPresented: $showAddFriend) {
            AddFriendSheet(engine: engine, initialQuery: DebugHooks.addFriendQuery)
        }
        .sheet(isPresented: $showMyCard) {
            MyCardSheet(engine: engine)
        }
        .sheet(item: $remarkTarget) { contact in
            RemarkEditSheet(engine: engine, contact: contact)
        }
        .sheet(item: $tagTarget) { contact in
            TagEditSheet(engine: engine, contact: contact)
        }
        .navigationDestination(isPresented: $showBlocked) {
            BlockedListView(engine: engine)
        }
        .navigationDestination(isPresented: $showTagManager) {
            TagManagerView(engine: engine, openChat: openChat)
        }
        .navigationDestination(item: $openedTag) { target in
            TaggedContactsView(engine: engine, tag: target.name, openChat: openChat)
        }
        .onAppear {
            guard !didApplyDebugHook else { return }
            didApplyDebugHook = true
            if let query = DebugHooks.addFriendQuery, !query.isEmpty {
                showAddFriend = true
            } else if DebugHooks.openTagManager {
                showTagManager = true
            } else if let tag = DebugHooks.openTag, !tag.isEmpty {
                openedTag = TagTarget(name: tag)
            }
        }
    }

    /// 最近有来往的联系人（按会话最后活跃时间倒序取前 6 个）
    private var frequentContacts: [UserPublic] {
        let activity = Dictionary(
            engine.conversations.map { ($0.peerId, $0.lastActivityAt) },
            uniquingKeysWith: { first, _ in first }
        )
        return engine.contacts
            .compactMap { contact -> (contact: UserPublic, at: Int64)? in
                guard let at = activity[contact.id], at > 0 else { return nil }
                return (contact, at)
            }
            .sorted { $0.at > $1.at }
            .prefix(6)
            .map(\.contact)
    }

    private func lastActivity(for peerId: String) -> Int64 {
        engine.conversations.first { $0.peerId == peerId }?.lastActivityAt ?? 0
    }

    private func activityText(_ at: Int64) -> String {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let delta = max(0, now - at)
        if delta < 60_000 { return "刚刚联系" }
        if delta < 3_600_000 { return "\(max(1, delta / 60_000)) 分钟前" }
        if delta < 86_400_000 { return "\(delta / 3_600_000) 小时前" }
        let days = delta / 86_400_000
        return days == 1 ? "昨天" : "\(days) 天前"
    }

    private func frequentRow(_ contact: UserPublic) -> some View {
        Button {
            openChat(contact.id)
        } label: {
            HStack(spacing: 12) {
                AvatarView(name: contact.displayName, id: contact.id, avatar: contact.avatar, online: contact.online, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(engine.displayName(for: contact.id))
                        .font(Theme.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    tagsLine(contact, limit: 2)
                }
                Spacer(minLength: 4)
                Text(activityText(lastActivity(for: contact.id)))
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func groupRow(_ tag: (name: String, count: Int)) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "tag.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Theme.avatarColor(seed: tag.name), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(tag.name)
                .font(Theme.listBody)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text("\(tag.count) 人")
                .font(Theme.listBody)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func contactRow(_ contact: UserPublic) -> some View {
        Button {
            openChat(contact.id)
        } label: {
            HStack(spacing: 12) {
                AvatarView(name: contact.displayName, id: contact.id, avatar: contact.avatar, online: contact.online, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(engine.displayName(for: contact.id))
                        .font(Theme.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle(for: contact))
                        .font(Theme.secondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    tagsLine(contact, limit: 3)
                }
                Spacer(minLength: 4)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                remarkTarget = contact
            } label: {
                Label("备注", systemImage: "pencil")
            }
            .tint(.orange)
            Button {
                tagTarget = contact
            } label: {
                Label("标签", systemImage: "tag")
            }
            .tint(.indigo)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                Task { @MainActor in
                    do {
                        try await engine.removeContact(userId: contact.id)
                    } catch {
                        errorText = error.localizedDescription
                    }
                }
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func tagsLine(_ contact: UserPublic, limit: Int) -> some View {
        let tags = engine.contactTags[contact.id] ?? []
        if !tags.isEmpty {
            HStack(spacing: 4) {
                ForEach(tags.prefix(limit), id: \.self) { TagChip(text: $0) }
                if tags.count > limit {
                    TagChip(text: "+\(tags.count - limit)")
                }
            }
            .padding(.top, 2)
        }
    }

    /// 有备注时副行保留对方真实昵称，避免只看到备注名
    private func subtitle(for contact: UserPublic) -> String {
        if let remark = engine.contactRemarks[contact.id], !remark.isEmpty {
            return "\(contact.displayName) · @\(contact.username)"
        }
        return "@\(contact.username)"
    }
}
