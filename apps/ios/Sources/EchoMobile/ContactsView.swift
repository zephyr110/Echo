import SwiftUI
import EchoKit

/// 联系人页：顶部三列入口卡（添加好友 / 我的名片 / 屏蔽名单）+ 联系人列表（备注优先显示）
struct ContactsView: View {
    let engine: ChatEngine
    var openChat: (String) -> Void

    @State private var showAddFriend = false
    @State private var showMyCard = false
    @State private var showBlocked = false
    @State private var remarkTarget: UserPublic?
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
                    ActionCard(title: "我的名片", subtitle: "分享用户名", systemImage: "person.text.rectangle", tint: .blue) {
                        showMyCard = true
                    }
                    ActionCard(title: "屏蔽名单", subtitle: "管理已屏蔽的人", systemImage: "hand.raised.fill", tint: .orange) {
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
        .navigationDestination(isPresented: $showBlocked) {
            BlockedListView(engine: engine)
        }
        .onAppear {
            guard !didApplyDebugHook, let query = DebugHooks.addFriendQuery, !query.isEmpty else { return }
            didApplyDebugHook = true
            showAddFriend = true
        }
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

    /// 有备注时副行保留对方真实昵称，避免只看到备注名
    private func subtitle(for contact: UserPublic) -> String {
        if let remark = engine.contactRemarks[contact.id], !remark.isEmpty {
            return "\(contact.displayName) · @\(contact.username)"
        }
        return "@\(contact.username)"
    }
}
