import SwiftUI
import EchoKit

/// navigationDestination(item:) 需要一个 Identifiable 的标签目标
struct TagTarget: Identifiable, Hashable {
    let name: String
    var id: String { name }
}

/// 联系人标签小徽片（参考设计里的灰色圆角小标签）
struct TagChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.metaMedium)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// 标签管理：列出全部标签（人数），新建、重命名、删除
struct TagManagerView: View {
    let engine: ChatEngine
    var openChat: (String) -> Void = { _ in }

    @State private var showNewTag = false
    @State private var renameTarget: String?
    @State private var renameText = ""
    @State private var deleteTarget: String?
    @State private var openedTag: TagTarget?
    @State private var didApplyDebugHook = false

    private var tags: [(name: String, count: Int)] { engine.tagCounts }

    var body: some View {
        List {
            Section {
                ForEach(tags, id: \.name) { tag in
                    Button {
                        openedTag = TagTarget(name: tag.name)
                    } label: {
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
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button {
                            renameText = tag.name
                            renameTarget = tag.name
                        } label: {
                            Label("重命名", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            deleteTarget = tag.name
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            } header: {
                Text("全部标签（\(tags.count)）").cardEdgeAligned()
            } footer: {
                if !tags.isEmpty {
                    Text("标签只保存在本机，用于给联系人分组；左滑可重命名或删除。").cardEdgeAligned()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("标签")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showNewTag = true
                } label: {
                    Image(systemName: "plus")
                }
                .tint(.primary)
                .accessibilityLabel("新建标签")
            }
        }
        .overlay {
            if tags.isEmpty {
                ContentUnavailableView {
                    Label("还没有标签", systemImage: "tag")
                } description: {
                    Text("点右上角「+」新建标签并选择联系人")
                }
            }
        }
        .sheet(isPresented: $showNewTag) {
            NewTagSheet(engine: engine)
        }
        .navigationDestination(item: $openedTag) { target in
            TaggedContactsView(engine: engine, tag: target.name, openChat: openChat)
        }
        .alert("重命名标签", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("标签名称", text: $renameText)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") {
                if let old = renameTarget {
                    engine.renameTag(old, to: renameText)
                }
                renameTarget = nil
            }
        } message: {
            Text("新名称会同步到该标签下的所有联系人。")
        }
        .confirmationDialog(
            "删除标签「\(deleteTarget ?? "")」？",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let name = deleteTarget { engine.deleteTag(name) }
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("只删除标签，不会删除联系人。")
        }
        .onAppear {
            guard !didApplyDebugHook else { return }
            didApplyDebugHook = true
            if DebugHooks.openNewTag { showNewTag = true }
        }
    }
}

/// 新建标签：输入名称 + 多选联系人
struct NewTagSheet: View {
    let engine: ChatEngine

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selected: Set<String> = []

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var exists: Bool {
        engine.tagCounts.contains { $0.name == trimmed }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("标签名称", text: $name)
                        .submitLabel(.done)
                } header: {
                    Text("名称").cardEdgeAligned()
                } footer: {
                    if exists {
                        Text("已有同名标签，保存后会把所选联系人加入该标签。").cardEdgeAligned()
                    } else {
                        Text("最多 12 个字。").cardEdgeAligned()
                    }
                }
                Section {
                    if engine.contacts.isEmpty {
                        Text("还没有联系人，先添加好友。")
                            .font(Theme.secondary)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(engine.contacts) { contact in
                            Button {
                                toggle(contact.id)
                            } label: {
                                HStack(spacing: 12) {
                                    AvatarView(name: contact.displayName, id: contact.id, avatar: contact.avatar, online: contact.online, size: 40)
                                    Text(engine.displayName(for: contact.id))
                                        .font(Theme.listBody)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Image(systemName: selected.contains(contact.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 21))
                                        .foregroundStyle(selected.contains(contact.id) ? Color.accentColor : Color.secondary.opacity(0.5))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("选择联系人（已选 \(selected.count)）").cardEdgeAligned()
                }
            }
            .navigationTitle("新建标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(trimmed.isEmpty || selected.isEmpty)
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

    private func save() {
        guard !trimmed.isEmpty, !selected.isEmpty else { return }
        // 超过 12 字按截断后的名称落库，与输入时的判重口径一致
        let tag = String(trimmed.prefix(12))
        for id in selected {
            var tags = engine.contactTags[id] ?? []
            if !tags.contains(tag) { tags.append(tag) }
            engine.setContactTags(tags, for: id)
        }
        dismiss()
    }
}

/// 某个标签下的联系人；左滑移出标签
struct TaggedContactsView: View {
    let engine: ChatEngine
    let tag: String
    var openChat: (String) -> Void = { _ in }

    private var contacts: [UserPublic] {
        engine.contacts.filter { engine.contactTags[$0.id]?.contains(tag) == true }
    }

    var body: some View {
        List {
            Section {
                ForEach(contacts) { contact in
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
                                Text("@\(contact.username)")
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
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            removeTag(contact)
                        } label: {
                            Label("移出标签", systemImage: "tag.slash")
                        }
                    }
                }
            } header: {
                Text("\(tag)（\(contacts.count)）").cardEdgeAligned()
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(tag)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if contacts.isEmpty {
                ContentUnavailableView {
                    Label("标签下没有联系人", systemImage: "tag")
                } description: {
                    Text("可在联系人资料页给联系人添加标签")
                }
            }
        }
    }

    private func removeTag(_ contact: UserPublic) {
        let remaining = (engine.contactTags[contact.id] ?? []).filter { $0 != tag }
        engine.setContactTags(remaining, for: contact.id)
    }
}

/// 给某个联系人编辑标签（勾选已有 + 新建）
struct TagEditSheet: View {
    let engine: ChatEngine
    let contact: UserPublic

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var newTag = ""
    @State private var loaded = false

    private var allTags: [String] {
        engine.tagCounts.map(\.name)
    }

    private var trimmedNew: String {
        newTag.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                if !allTags.isEmpty {
                    Section {
                        ForEach(allTags, id: \.self) { tag in
                            Button {
                                toggle(tag)
                            } label: {
                                HStack {
                                    Text(tag)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: selected.contains(tag) ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 21))
                                        .foregroundStyle(selected.contains(tag) ? Color.accentColor : Color.secondary.opacity(0.5))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text("已有标签").cardEdgeAligned()
                    }
                }
                Section {
                    HStack(spacing: 8) {
                        TextField("新建标签", text: $newTag)
                            .submitLabel(.done)
                            .onSubmit { addNewTag() }
                        Button("添加") { addNewTag() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(trimmedNew.isEmpty)
                    }
                } header: {
                    Text("新建标签").cardEdgeAligned()
                } footer: {
                    Text("标签只保存在本机，仅自己可见。").cardEdgeAligned()
                }
            }
            .navigationTitle("编辑标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                }
            }
            .onAppear {
                guard !loaded else { return }
                selected = Set(engine.contactTags[contact.id] ?? [])
                loaded = true
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func toggle(_ tag: String) {
        if selected.contains(tag) {
            selected.remove(tag)
        } else {
            selected.insert(tag)
        }
    }

    private func addNewTag() {
        let tag = String(trimmedNew.prefix(12))
        guard !tag.isEmpty else { return }
        selected.insert(tag)
        newTag = ""
    }

    private func save() {
        engine.setContactTags(Array(selected), for: contact.id)
        dismiss()
    }
}
