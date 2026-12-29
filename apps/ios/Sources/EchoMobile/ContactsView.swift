import SwiftUI
import EchoKit

struct ContactsView: View {
    let engine: ChatEngine
    var openChat: (String) -> Void

    @State private var query = ""
    @State private var results: [UserPublic] = []
    @State private var searching = false
    @State private var errorText: String?
    @State private var pendingAdd: String?

    var body: some View {
        List {
            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if !results.isEmpty {
                Section("搜索结果") {
                    ForEach(results) { user in
                        resultRow(user)
                    }
                }
            }
            Section("联系人（\(engine.contacts.count)）") {
                ForEach(engine.contacts) { contact in
                    Button {
                        openChat(contact.id)
                    } label: {
                        HStack(spacing: 10) {
                            AvatarView(name: contact.displayName, id: contact.id, online: contact.online, size: 38)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(contact.displayName)
                                    .font(.system(size: 15, weight: .medium))
                                    .lineLimit(1)
                                Text("@\(contact.username)")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("联系人")
        .searchable(text: $query, prompt: "搜索用户名")
        .overlay {
            if engine.contacts.isEmpty && results.isEmpty && query.isEmpty {
                ContentUnavailableView {
                    Label("暂无联系人", systemImage: "person.2")
                } description: {
                    Text("搜索用户名添加联系人")
                }
            }
        }
        .task(id: query) {
            let trimmed = query.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else {
                results = []
                errorText = nil
                return
            }
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await runSearch(trimmed)
        }
    }

    @ViewBuilder
    private func resultRow(_ user: UserPublic) -> some View {
        HStack(spacing: 10) {
            AvatarView(name: user.displayName, id: user.id, online: user.online, size: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(user.displayName)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                Text("@\(user.username)")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if isContact(user.id) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("已是联系人")
            } else {
                Button(pendingAdd == user.id ? "添加中…" : "添加") {
                    Task { @MainActor in await add(user) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(pendingAdd == user.id)
            }
        }
    }

    private func isContact(_ id: String) -> Bool {
        engine.contacts.contains { $0.id == id }
    }

    private func add(_ user: UserPublic) async {
        pendingAdd = user.id
        defer { pendingAdd = nil }
        do {
            try await engine.addContact(userId: user.id)
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func runSearch(_ trimmed: String) async {
        searching = true
        defer { searching = false }
        do {
            let users = try await engine.searchUsers(trimmed)
            // .task(id: query) 取消后 WS 请求仍会返回：丢弃过期结果，别覆盖清空/新查询的结果
            guard !Task.isCancelled else { return }
            results = users
            errorText = nil
        } catch {
            guard !Task.isCancelled else { return }
            errorText = error.localizedDescription
        }
    }
}
