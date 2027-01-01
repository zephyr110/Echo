import SwiftUI
import EchoKit

/// 转发消息：搜索 + 联系人与群聊多选；复用原消息 payload（附件 FileRef 不重新上传）
struct ForwardSheet: View {
    let engine: ChatEngine
    let message: StoredMessage

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected: Set<String> = []
    @State private var sending = false
    @State private var errorText: String?

    private struct Target: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let isGroup: Bool
        let contact: UserPublic?
        let group: GroupDto?
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var contactTargets: [Target] {
        engine.contacts.compactMap { contact in
            let name = engine.displayName(for: contact.id)
            if !trimmedQuery.isEmpty {
                let haystack = "\(name) \(contact.displayName) \(contact.username)".lowercased()
                guard haystack.contains(trimmedQuery) else { return nil }
            }
            return Target(
                id: contact.id,
                title: name,
                subtitle: "@\(contact.username)",
                isGroup: false,
                contact: contact,
                group: nil
            )
        }
    }

    private var groupTargets: [Target] {
        engine.groups.compactMap { group in
            let name = engine.displayName(for: group.id)
            if !trimmedQuery.isEmpty, !name.lowercased().contains(trimmedQuery) { return nil }
            return Target(
                id: group.id,
                title: name,
                subtitle: "\(group.members.count) 位成员",
                isGroup: true,
                contact: nil,
                group: group
            )
        }
    }

    private var isEmptyResult: Bool {
        contactTargets.isEmpty && groupTargets.isEmpty
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorText {
                    Text(errorText)
                        .font(Theme.caption)
                        .foregroundStyle(.red)
                }

                Section {
                    Text(message.payload.preview)
                        .font(Theme.secondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } header: {
                    Text("转发内容").cardEdgeAligned()
                }

                if !contactTargets.isEmpty {
                    Section {
                        ForEach(contactTargets) { target in
                            targetRow(target)
                        }
                    } header: {
                        Text("联系人").cardEdgeAligned()
                    }
                }

                if !groupTargets.isEmpty {
                    Section {
                        ForEach(groupTargets) { target in
                            targetRow(target)
                        }
                    } header: {
                        Text("群聊").cardEdgeAligned()
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索联系人或群聊")
            .navigationTitle("转发给")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sendTitle) { send() }
                        .disabled(selected.isEmpty || sending)
                }
            }
            .overlay {
                if isEmptyResult {
                    ContentUnavailableView {
                        Label("没有匹配的联系人或群聊", systemImage: "magnifyingglass")
                    } description: {
                        Text("换个关键词试试")
                    }
                }
            }
        }
    }

    private var sendTitle: String {
        if sending { return "发送中…" }
        return selected.isEmpty ? "发送" : "发送 (\(selected.count))"
    }

    @ViewBuilder
    private func targetRow(_ target: Target) -> some View {
        Button {
            toggle(target.id)
        } label: {
            HStack(spacing: 12) {
                if target.isGroup, let group = target.group {
                    GroupAvatarView(members: group.members, size: 40)
                } else if let contact = target.contact {
                    AvatarView(name: contact.displayName, id: contact.id, avatar: contact.avatar, online: contact.online, size: 40)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.title)
                        .font(Theme.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(target.subtitle)
                        .font(Theme.secondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: selected.contains(target.id) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(selected.contains(target.id) ? Color.accentColor : Color.secondary.opacity(0.5))
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(target.title)\(selected.contains(target.id) ? "，已选" : "")")
    }

    private func toggle(_ id: String) {
        if selected.contains(id) {
            selected.remove(id)
        } else {
            selected.insert(id)
        }
    }

    private func send() {
        guard !sending, !selected.isEmpty else { return }
        sending = true
        errorText = nil
        // 按列表展示顺序依次发送，失败不中断，最后汇总
        let targetIds = (contactTargets.map(\.id) + groupTargets.map(\.id)).filter { selected.contains($0) }
        let payload = message.payload
        Task { @MainActor in
            defer { sending = false }
            var firstError: String?
            var failures = 0
            for targetId in targetIds {
                do {
                    try await engine.send(payload: payload, to: targetId)
                } catch {
                    failures += 1
                    if firstError == nil { firstError = error.localizedDescription }
                }
            }
            if failures == 0 {
                dismiss()
            } else {
                errorText = "\(failures) 个会话发送失败：\(firstError ?? "未知错误")"
            }
        }
    }
}
