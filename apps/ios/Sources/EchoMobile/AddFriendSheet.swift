import SwiftUI
import UIKit
import EchoKit

/// 添加好友：搜索用户名/昵称并添加；底部可复制我的用户名
struct AddFriendSheet: View {
    let engine: ChatEngine
    var initialQuery: String? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [UserPublic] = []
    @State private var searching = false
    @State private var errorText: String?
    @State private var pendingAdd: String?
    @State private var copiedUsername = false
    @FocusState private var searchFocused: Bool
    @State private var loaded = false

    init(engine: ChatEngine, initialQuery: String? = nil) {
        self.engine = engine
        self.initialQuery = initialQuery
        _query = State(initialValue: initialQuery ?? "")
    }

    private var trimmed: String {
        query.trimmingCharacters(in: .whitespaces)
    }

    private var me: UserPublic? { engine.me }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                List {
                    if !trimmed.isEmpty {
                        Section {
                            if let errorText {
                                Text(errorText)
                                    .font(Theme.caption)
                                    .foregroundStyle(.red)
                            } else if results.isEmpty {
                                Text(searching ? "搜索中…" : "未找到匹配的用户")
                                    .font(Theme.secondary)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(results) { user in
                                    resultRow(user)
                                }
                            }
                        } header: {
                            Text("搜索结果").cardEdgeAligned()
                        }
                    }
                    Section {
                        HStack(spacing: 12) {
                            AvatarView(name: me?.displayName ?? "", id: me?.id ?? "", avatar: me?.avatar, size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(me?.displayName ?? "我")
                                    .font(Theme.rowTitle)
                                    .lineLimit(1)
                                Text("@\(me?.username ?? "")")
                                    .font(Theme.secondary)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Button(copiedUsername ? "已复制" : "复制") {
                                UIPasteboard.general.string = me?.username ?? ""
                                copiedUsername = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled((me?.username ?? "").isEmpty)
                        }
                        .padding(.vertical, 2)
                    } header: {
                        Text("我的用户名").cardEdgeAligned()
                    } footer: {
                        Text("把用户名告诉好友，对方搜索后即可添加你。").cardEdgeAligned()
                    }
                }
                .listStyle(.insetGrouped)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("添加好友")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task(id: query) {
                let q = trimmed
                guard !q.isEmpty else {
                    results = []
                    errorText = nil
                    return
                }
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                await runSearch(q)
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                // 启动参数预填查询词时不抢焦点，方便截图核对结果列表
                if initialQuery == nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { searchFocused = true }
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("搜索用户名或昵称", text: $query)
                .font(Theme.body)
                .focused($searchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !query.isEmpty {
                Button {
                    query = ""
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

    @ViewBuilder
    private func resultRow(_ user: UserPublic) -> some View {
        HStack(spacing: 12) {
            AvatarView(name: user.displayName, id: user.id, avatar: user.avatar, online: user.online, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(user.displayName)
                    .font(Theme.rowTitle)
                    .lineLimit(1)
                Text("@\(user.username)")
                    .font(Theme.secondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if isContact(user.id) {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                    Text("已添加")
                }
                .font(Theme.secondary)
                .foregroundStyle(.secondary)
                .accessibilityLabel("已是联系人")
            } else {
                Button(pendingAdd == user.id ? "添加中…" : "添加") {
                    Task { @MainActor in await add(user) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(pendingAdd == user.id)
            }
        }
        .padding(.vertical, 2)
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

    private func runSearch(_ q: String) async {
        searching = true
        defer { searching = false }
        do {
            let users = try await engine.searchUsers(q)
            // 取消后 WS 请求仍会返回：丢弃过期结果，别覆盖清空/新查询的结果
            guard !Task.isCancelled else { return }
            results = users
            errorText = nil
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            errorText = error.localizedDescription
        }
    }
}

/// 我的名片：头像、昵称、用户名，一键复制用户名分享给好友
struct MyCardSheet: View {
    let engine: ChatEngine

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var me: UserPublic? { engine.me }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                VStack(spacing: 10) {
                    AvatarView(name: me?.displayName ?? "", id: me?.id ?? "", avatar: me?.avatar, size: 88)
                    Text(me?.displayName ?? "")
                        .font(Theme.title)
                    Text("@\(me?.username ?? "")")
                        .font(Theme.secondary)
                        .foregroundStyle(.secondary)
                    if let signature = me?.signature, !signature.isEmpty {
                        Text(signature)
                            .font(Theme.secondary)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .padding(.horizontal, 16)
                .background(CardStyle.fill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(CardStyle.stroke, lineWidth: 0.5))
                .padding(.horizontal, 20)

                Button {
                    UIPasteboard.general.string = me?.username ?? ""
                    copied = true
                } label: {
                    Label(copied ? "已复制用户名" : "复制用户名", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 20)
                .disabled((me?.username ?? "").isEmpty)

                Text("把用户名告诉好友，对方在「添加好友」中搜索即可添加你。")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)

                Spacer(minLength: 0)
            }
            .padding(.top, 12)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("我的名片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
