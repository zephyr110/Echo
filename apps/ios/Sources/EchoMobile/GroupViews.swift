import SwiftUI
import EchoKit

/// 发起群聊：多选联系人 + 可选群名；群名留空时默认用成员昵称「、」拼接
struct CreateGroupSheet: View {
    let engine: ChatEngine
    var onCreated: (GroupDto) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selected: Set<String> = []
    @State private var creating = false
    @State private var errorText: String?

    private var defaultName: String {
        Self.joinNames(engine.contacts.filter { selected.contains($0.id) }.map { engine.displayName(for: $0.id) })
    }

    private var submittedName: String {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? defaultName : String(typed.prefix(64))
    }

    /// 默认群名用「、」拼接，超过服务端 64 字符上限时截断
    static func joinNames(_ names: [String]) -> String {
        var result = ""
        for name in names {
            let next = result.isEmpty ? name : result + "、" + name
            if next.count > 64 {
                return result.isEmpty ? String(next.prefix(64)) : result
            }
            result = next
        }
        return result
    }

    var body: some View {
        NavigationStack {
            Group {
                if engine.contacts.isEmpty {
                    ContentUnavailableView {
                        Label("还没有联系人", systemImage: "person.2")
                    } description: {
                        Text("先添加好友，再发起群聊。")
                    }
                } else {
                    List {
                        if let errorText {
                            Text(errorText)
                                .font(Theme.caption)
                                .foregroundStyle(.red)
                        }
                        Section {
                            TextField("群聊名称（可选）", text: $name)
                                .submitLabel(.done)
                        } header: {
                            Text("群聊名称").cardEdgeAligned()
                        } footer: {
                            if defaultName.isEmpty {
                                Text("留空则使用成员昵称作为群聊名称。").cardEdgeAligned()
                            } else {
                                Text("留空将使用「\(defaultName)」。").cardEdgeAligned()
                            }
                        }
                        Section {
                            ForEach(engine.contacts) { contact in
                                MemberPickerRow(
                                    engine: engine,
                                    contact: contact,
                                    isSelected: selected.contains(contact.id)
                                ) {
                                    toggle(contact.id)
                                }
                            }
                        } header: {
                            Text("选择成员（已选 \(selected.count)）").cardEdgeAligned()
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("发起群聊")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(creating ? "创建中…" : "完成") { create() }
                        .disabled(selected.isEmpty || creating)
                }
            }
        }
    }

    private func toggle(_ id: String) {
        if selected.contains(id) {
            selected.remove(id)
        } else {
            selected.insert(id)
        }
    }

    private func create() {
        guard !creating, !selected.isEmpty else { return }
        creating = true
        errorText = nil
        let groupName = submittedName
        let memberIds = engine.contacts.map(\.id).filter { selected.contains($0) }
        Task { @MainActor in
            defer { creating = false }
            do {
                let group = try await engine.createGroup(name: groupName.isEmpty ? nil : groupName, memberIds: memberIds)
                onCreated(group)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

/// 添加群成员：从联系人里多选，已在群里的不出现
struct AddMembersSheet: View {
    let engine: ChatEngine
    let groupId: String

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var adding = false
    @State private var errorText: String?

    private var candidates: [UserPublic] {
        let existing = Set(engine.groups.first { $0.id == groupId }?.members.map(\.id) ?? [])
        return engine.contacts.filter { !existing.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if candidates.isEmpty {
                    ContentUnavailableView {
                        Label("没有可添加的联系人", systemImage: "person.2")
                    } description: {
                        Text("你的联系人都已在群里，或可先添加好友。")
                    }
                } else {
                    List {
                        if let errorText {
                            Text(errorText)
                                .font(Theme.caption)
                                .foregroundStyle(.red)
                        }
                        Section {
                            ForEach(candidates) { contact in
                                MemberPickerRow(
                                    engine: engine,
                                    contact: contact,
                                    isSelected: selected.contains(contact.id)
                                ) {
                                    toggle(contact.id)
                                }
                            }
                        } header: {
                            Text("选择联系人").cardEdgeAligned()
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("添加成员")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(adding ? "添加中…" : "添加") { add() }
                        .disabled(selected.isEmpty || adding)
                }
            }
        }
    }

    private func toggle(_ id: String) {
        if selected.contains(id) {
            selected.remove(id)
        } else {
            selected.insert(id)
        }
    }

    private func add() {
        guard !adding, !selected.isEmpty else { return }
        adding = true
        errorText = nil
        let userIds = candidates.map(\.id).filter { selected.contains($0) }
        Task { @MainActor in
            defer { adding = false }
            do {
                try await engine.addGroupMembers(groupId, userIds: userIds)
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

/// 联系人多选行（发起群聊 / 添加成员共用）
private struct MemberPickerRow: View {
    let engine: ChatEngine
    let contact: UserPublic
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                AvatarView(name: contact.displayName, id: contact.id, avatar: contact.avatar, online: contact.online, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(engine.displayName(for: contact.id))
                        .font(Theme.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("@\(contact.username)")
                        .font(Theme.secondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(engine.displayName(for: contact.id))\(isSelected ? "，已选" : "")")
    }
}

/// 群聊资料：改名、成员列表（群主可左滑移出）、添加成员、退出群聊
struct GroupProfileView: View {
    let engine: ChatEngine
    let groupId: String

    @Environment(\.dismiss) private var dismiss
    @State private var showRename = false
    @State private var renameText = ""
    @State private var showAddMembers = false
    @State private var showLeaveConfirm = false
    @State private var removeTarget: UserPublic?
    @State private var actionError: String?

    private var group: GroupDto? {
        engine.groups.first { $0.id == groupId }
    }

    private var isOwner: Bool {
        group?.ownerId == engine.me?.id
    }

    var body: some View {
        NavigationStack {
            Group {
                if let group {
                    form(for: group)
                } else {
                    ContentUnavailableView(
                        "群聊不存在",
                        systemImage: "person.3",
                        description: Text("你可能已退出或被移出该群聊")
                    )
                }
            }
            .navigationTitle("群聊资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(isPresented: $showAddMembers) {
                AddMembersSheet(engine: engine, groupId: groupId)
            }
        }
    }

    private func form(for group: GroupDto) -> some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    GroupAvatarView(members: group.members, size: 72)
                    Text(displayName(group))
                        .font(Theme.title)
                    Text("\(group.members.count) 位成员")
                        .font(Theme.secondary)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            Section {
                Button {
                    renameText = group.name
                    showRename = true
                } label: {
                    HStack {
                        Text("群聊名称")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(displayName(group))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } footer: {
                Text("群内成员都可以修改群聊名称。").cardEdgeAligned()
            }

            Section {
                Toggle(isOn: Binding(
                    get: { engine.isPinned(groupId) },
                    set: { engine.setPinned($0, for: groupId) }
                )) {
                    Label("置顶聊天", systemImage: "pin")
                }
                Toggle(isOn: Binding(
                    get: { engine.isMuted(groupId) },
                    set: { engine.setMuted($0, for: groupId) }
                )) {
                    Label("消息免打扰", systemImage: "bell.slash")
                }
            } footer: {
                Text("置顶与免打扰只保存在本机。").cardEdgeAligned()
            }

            Section {
                ForEach(group.members) { member in
                    memberRow(member, in: group)
                }
                Button {
                    showAddMembers = true
                } label: {
                    Label("添加成员", systemImage: "person.badge.plus")
                }
            } header: {
                Text("群成员（\(group.members.count)）").cardEdgeAligned()
            } footer: {
                if let actionError {
                    Text(actionError)
                        .foregroundStyle(.red)
                        .cardEdgeAligned()
                } else if isOwner {
                    Text("左滑成员可将其移出群聊。").cardEdgeAligned()
                }
            }

            Section {
                Button("退出群聊", role: .destructive) {
                    showLeaveConfirm = true
                }
                .alert("退出群聊？", isPresented: $showLeaveConfirm) {
                    Button("退出", role: .destructive) { leave() }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("退出后本机的群聊记录会一并清除。")
                }
            } footer: {
                Text("退出后本机的群聊记录会一并清除。").cardEdgeAligned()
            }
        }
        .alert("修改群聊名称", isPresented: $showRename) {
            TextField("群聊名称", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") { rename() }
        } message: {
            Text("群内成员都会看到新名称。")
        }
        .confirmationDialog(
            "移出群聊",
            isPresented: Binding(
                get: { removeTarget != nil },
                set: { if !$0 { removeTarget = nil } }
            ),
            titleVisibility: .visible,
            presenting: removeTarget
        ) { target in
            Button("移出 \(engine.memberName(for: target.id))", role: .destructive) { remove(target) }
        } message: { _ in
            Text("被移出的成员将无法继续收到群消息。")
        }
    }

    private func memberRow(_ member: UserPublic, in group: GroupDto) -> some View {
        HStack(spacing: 12) {
            AvatarView(name: member.displayName, id: member.id, avatar: member.avatar, online: nil, size: 40)
            Text(engine.memberName(for: member.id))
                .font(Theme.listTitle)
                .lineLimit(1)
            Spacer(minLength: 4)
            if member.id == engine.me?.id {
                badge("我")
            }
            if member.id == group.ownerId {
                badge("群主")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if isOwner, member.id != engine.me?.id {
                Button(role: .destructive) {
                    removeTarget = member
                } label: {
                    Label("移出", systemImage: "person.badge.minus")
                }
            }
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(Theme.metaMedium)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }

    private func displayName(_ group: GroupDto) -> String {
        group.name.isEmpty ? "群聊" : group.name
    }

    private func rename() {
        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        actionError = nil
        Task { @MainActor in
            do {
                try await engine.renameGroup(groupId, name: String(trimmed.prefix(64)))
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func remove(_ target: UserPublic) {
        removeTarget = nil
        actionError = nil
        Task { @MainActor in
            do {
                try await engine.removeGroupMember(groupId, userId: target.id)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func leave() {
        actionError = nil
        Task { @MainActor in
            do {
                try await engine.leaveGroup(groupId)
                dismiss()
            } catch {
                actionError = error.localizedDescription
            }
        }
    }
}
