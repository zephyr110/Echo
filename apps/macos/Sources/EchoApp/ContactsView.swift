import SwiftUI
import EchoKit

struct ContactsView: View {
    let engine: ChatEngine
    var onOpenChat: (String) -> Void

    @State private var query = ""
    @State private var results: [UserPublic] = []
    @State private var searching = false
    @State private var errorText: String?
    @State private var pendingAdd: String?
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchField
            if let errorText {
                Text(errorText)
                    .font(Theme.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
            }
            List {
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
                            onOpenChat(contact.id)
                        } label: {
                            HStack(spacing: 10) {
                                AvatarView(name: contact.displayName, id: contact.id, online: contact.online, size: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(contact.displayName)
                                        .font(Theme.bodyMedium)
                                        .lineLimit(1)
                                    Text("@\(contact.username)")
                                        .font(Theme.secondary)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("发消息") { onOpenChat(contact.id) }
                            Divider()
                            Button("删除联系人", role: .destructive) {
                                Task { @MainActor in try? await engine.removeContact(userId: contact.id) }
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if engine.contacts.isEmpty && results.isEmpty && query.isEmpty {
                    ContentUnavailableView {
                        Label("暂无联系人", systemImage: "person.2")
                    } description: {
                        Text("搜索用户名添加联系人")
                    }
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

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "person.badge.plus")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            TextField("搜索用户名", text: $query)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .focused($searchFocused)
            if searching {
                ProgressView().controlSize(.mini)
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
    }

    @ViewBuilder
    private func resultRow(_ user: UserPublic) -> some View {
        HStack(spacing: 10) {
            AvatarView(name: user.displayName, id: user.id, online: user.online, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(user.displayName)
                    .font(Theme.bodyMedium)
                    .lineLimit(1)
                Text("@\(user.username)")
                    .font(Theme.secondary)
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
        .padding(.vertical, 8)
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
            results = try await engine.searchUsers(trimmed)
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }
}
