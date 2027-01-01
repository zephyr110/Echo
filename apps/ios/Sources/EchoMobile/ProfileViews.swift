import SwiftUI
import PhotosUI
import UIKit
import EchoKit

/// 编辑自己的资料（头像、昵称、签名）
struct ProfileEditView: View {
    let engine: ChatEngine

    @Environment(\.dismiss) private var dismiss
    @State private var displayName = ""
    @State private var signature = ""
    /// nil 未改 / "" 恢复默认 / data URL 新头像
    @State private var avatarOverride: String?
    @State private var photoItem: PhotosPickerItem?
    @State private var processingPhoto = false
    @State private var saving = false
    @State private var errorText: String?
    @State private var copiedUsername = false
    @State private var loaded = false

    private var me: UserPublic? { engine.me }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        ZStack(alignment: .bottomTrailing) {
                            AvatarView(
                                name: me?.displayName ?? "",
                                id: me?.id ?? "",
                                avatar: effectiveAvatar,
                                size: 96
                            )
                            Image(systemName: "camera.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(Color.accentColor, in: Circle())
                                .overlay(Circle().strokeBorder(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 2))
                                .offset(x: 3, y: 3)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(processingPhoto)
                    .accessibilityLabel("更换头像")
                    Text(processingPhoto ? "正在处理头像…" : "点按更换头像")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                    if hasCustomAvatar {
                        Button("恢复默认头像") {
                            avatarOverride = ""
                        }
                        .font(Theme.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }
            Section {
                TextField("显示名称", text: $displayName)
                TextField("签名", text: $signature)
            } header: {
                Text("资料").cardEdgeAligned()
            }
            Section {
                HStack {
                    Text("@\(me?.username ?? "")")
                        .textSelection(.enabled)
                    Spacer()
                    Button(copiedUsername ? "已复制" : "复制") {
                        UIPasteboard.general.string = me?.username ?? ""
                        copiedUsername = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled((me?.username ?? "").isEmpty)
                }
            } header: {
                Text("用户名").cardEdgeAligned()
            }
            if let errorText {
                Text(errorText)
                    .font(Theme.caption)
                    .foregroundStyle(.red)
            }
        }
        .navigationTitle("编辑资料")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(saving ? "保存中…" : "保存") { save() }
                    .disabled(saving || processingPhoto || !isDirty)
            }
        }
        .onAppear {
            guard !loaded else { return }
            displayName = me?.displayName ?? ""
            signature = me?.signature ?? ""
            loaded = true
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { @MainActor in
                await loadAvatar(item)
                photoItem = nil
            }
        }
    }

    private var effectiveAvatar: String? {
        avatarOverride ?? me?.avatar
    }

    private var hasCustomAvatar: Bool {
        !(effectiveAvatar ?? "").isEmpty
    }

    private var isDirty: Bool {
        let name = displayName.trimmingCharacters(in: .whitespaces)
        let nameChanged = !name.isEmpty && name != (me?.displayName ?? "")
        let signatureChanged = signature != (me?.signature ?? "")
        let avatarChanged = avatarOverride != nil && avatarOverride != (me?.avatar ?? "")
        return nameChanged || signatureChanged || avatarChanged
    }

    private func loadAvatar(_ item: PhotosPickerItem) async {
        processingPhoto = true
        defer { processingPhoto = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let avatar = AvatarImage.makeDataURL(from: image) else {
                errorText = "无法读取所选照片"
                return
            }
            avatarOverride = avatar
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func save() {
        guard isDirty, !saving else { return }
        saving = true
        errorText = nil
        let name = displayName.trimmingCharacters(in: .whitespaces)
        let sig = signature
        let avatar = avatarOverride
        Task { @MainActor in
            defer { saving = false }
            do {
                _ = try await engine.updateProfile(displayName: name.isEmpty ? nil : name, avatar: avatar, signature: sig)
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

/// 联系人资料：展示名（备注优先）、备注编辑、安全码核对、屏蔽/解除屏蔽
struct ContactProfileView: View {
    let engine: ChatEngine
    let contact: UserPublic

    @Environment(\.dismiss) private var dismiss
    @State private var safetyNumber: String?
    @State private var safetyError: String?
    @State private var actionError: String?
    @State private var copied = false
    @State private var showRemarkEditor = false
    @State private var showTagEditor = false

    private var user: UserPublic {
        engine.contacts.first { $0.id == contact.id } ?? contact
    }

    /// 备注优先的显示名；有备注时下方再标一行对方昵称
    private var remark: String? {
        engine.contactRemarks[user.id]
    }

    private var displayName: String {
        engine.displayName(for: user.id)
    }

    private var blocked: Bool {
        engine.blockedUserIds.contains(user.id)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 8) {
                        AvatarView(name: user.displayName, id: user.id, avatar: user.avatar, online: user.online, size: 72)
                        Text(displayName)
                            .font(Theme.title)
                        if let remark, !remark.isEmpty {
                            Text("昵称 \(user.displayName)")
                                .font(Theme.secondary)
                                .foregroundStyle(.secondary)
                        }
                        Text("@\(user.username)")
                            .font(Theme.secondary)
                            .foregroundStyle(.secondary)
                        if let signature = user.signature, !signature.isEmpty {
                            Text(signature)
                                .font(Theme.secondary)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }

                Section {
                    Button {
                        showRemarkEditor = true
                    } label: {
                        HStack {
                            Text("备注名")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(remark ?? "未设置")
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        showTagEditor = true
                    } label: {
                        HStack(spacing: 8) {
                            Text("标签")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            let tags = engine.contactTags[user.id] ?? []
                            if tags.isEmpty {
                                Text("未设置")
                                    .foregroundStyle(.secondary)
                            } else {
                                HStack(spacing: 4) {
                                    ForEach(tags.prefix(2), id: \.self) { TagChip(text: $0) }
                                    if tags.count > 2 {
                                        TagChip(text: "+\(tags.count - 2)")
                                    }
                                }
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } footer: {
                    Text("备注名与标签只保存在本机，仅自己可见。").cardEdgeAligned()
                }

                Section {
                    if let safetyNumber {
                        Text(Self.grouped(safetyNumber))
                            .font(Theme.mono)
                            .lineSpacing(4)
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .accessibilityLabel("安全码 \(safetyNumber)")
                        Button(copied ? "已复制" : "复制安全码") {
                            UIPasteboard.general.string = safetyNumber
                            copied = true
                        }
                    } else {
                        Text(safetyError ?? "发送一条消息后可查看安全码")
                            .font(Theme.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("安全码").cardEdgeAligned()
                } footer: {
                    Text("与对方当面或通过其他可信渠道核对，一致则未被中间人攻击。").cardEdgeAligned()
                }

                Section {
                    Button(blocked ? "解除屏蔽" : "屏蔽此联系人", role: blocked ? nil : .destructive) {
                        toggleBlock()
                    }
                } footer: {
                    if let actionError {
                        Text(actionError)
                            .foregroundStyle(.red)
                    } else {
                        Text("屏蔽后双方都无法向对方发送消息；可在此处随时解除。").cardEdgeAligned()
                    }
                }
            }
            .navigationTitle("联系人资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear { loadSafetyNumber() }
            .task {
                if DebugHooks.openRemarkEditor {
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    showRemarkEditor = true
                } else if DebugHooks.openTagEditor {
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    showTagEditor = true
                }
            }
            .sheet(isPresented: $showRemarkEditor) {
                RemarkEditSheet(engine: engine, contact: user)
            }
            .sheet(isPresented: $showTagEditor) {
                TagEditSheet(engine: engine, contact: user)
            }
        }
    }

    private func loadSafetyNumber() {
        do {
            safetyNumber = try engine.safetyNumber(for: user.id)
        } catch {
            safetyError = error.localizedDescription
        }
    }

    private func toggleBlock() {
        actionError = nil
        Task { @MainActor in
            do {
                if blocked {
                    try await engine.unblock(userId: user.id)
                } else {
                    try await engine.block(userId: user.id)
                }
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    /// 安全码 12 组 5 位数字，按每行 4 组排版便于逐组核对
    static func grouped(_ number: String) -> String {
        let groups = number.split(separator: " ")
        return stride(from: 0, to: groups.count, by: 4).map { start in
            groups[start..<min(start + 4, groups.count)].joined(separator: " ")
        }.joined(separator: "\n")
    }
}

/// 修改联系人备注名（只存本机；留空保存即清除）
struct RemarkEditSheet: View {
    let engine: ChatEngine
    let contact: UserPublic

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var loaded = false
    @FocusState private var focused: Bool

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var unchanged: Bool {
        trimmed == (engine.contactRemarks[contact.id] ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(contact.displayName, text: $text)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit { save() }
                } header: {
                    Text("备注名").cardEdgeAligned()
                } footer: {
                    Text("备注名只保存在本机，仅自己可见；留空保存可清除。").cardEdgeAligned()
                }
            }
            .navigationTitle("设置备注名")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(unchanged)
                }
            }
            .onAppear {
                guard !loaded else { return }
                text = engine.contactRemarks[contact.id] ?? ""
                loaded = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { focused = true }
            }
        }
        .presentationDetents([.medium])
    }

    private func save() {
        engine.setContactRemark(trimmed, for: contact.id)
        dismiss()
    }
}
