import SwiftUI
import UIKit
import EchoKit

/// 编辑自己的资料（昵称、签名）
struct ProfileEditView: View {
    let engine: ChatEngine

    @Environment(\.dismiss) private var dismiss
    @State private var displayName = ""
    @State private var signature = ""
    @State private var saving = false
    @State private var errorText: String?
    @State private var loaded = false

    private var me: UserPublic? { engine.me }

    var body: some View {
        Form {
            Section {
                HStack {
                    Spacer()
                    AvatarView(name: me?.displayName ?? "", id: me?.id ?? "", size: 64)
                    Spacer()
                }
                .listRowBackground(Color.clear)
            }
            Section("资料") {
                TextField("显示名称", text: $displayName)
                TextField("签名", text: $signature)
            }
            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .navigationTitle("编辑资料")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(saving ? "保存中…" : "保存") { save() }
                    .disabled(saving || !isDirty)
            }
        }
        .onAppear {
            guard !loaded else { return }
            displayName = me?.displayName ?? ""
            signature = me?.signature ?? ""
            loaded = true
        }
    }

    private var isDirty: Bool {
        let name = displayName.trimmingCharacters(in: .whitespaces)
        let nameChanged = !name.isEmpty && name != (me?.displayName ?? "")
        return nameChanged || signature != (me?.signature ?? "")
    }

    private func save() {
        guard isDirty, !saving else { return }
        saving = true
        errorText = nil
        let name = displayName.trimmingCharacters(in: .whitespaces)
        let sig = signature
        Task { @MainActor in
            defer { saving = false }
            do {
                _ = try await engine.updateProfile(displayName: name.isEmpty ? nil : name, avatar: nil, signature: sig)
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

/// 联系人资料：签名、安全码核对、屏蔽/解除屏蔽
struct ContactProfileView: View {
    let engine: ChatEngine
    let contact: UserPublic

    @Environment(\.dismiss) private var dismiss
    @State private var safetyNumber: String?
    @State private var safetyError: String?
    @State private var actionError: String?
    @State private var copied = false

    private var user: UserPublic {
        engine.contacts.first { $0.id == contact.id } ?? contact
    }

    private var blocked: Bool {
        engine.blockedUserIds.contains(user.id)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 8) {
                        AvatarView(name: user.displayName, id: user.id, online: user.online, size: 64)
                        Text(user.displayName)
                            .font(.system(size: 20, weight: .semibold))
                        Text("@\(user.username)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let signature = user.signature, !signature.isEmpty {
                            Text(signature)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .listRowBackground(Color.clear)
                }

                Section {
                    if let safetyNumber {
                        Text(Self.grouped(safetyNumber))
                            .font(.system(size: 15, weight: .medium, design: .monospaced))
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
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("安全码")
                } footer: {
                    Text("与对方当面或通过其他可信渠道核对，一致则未被中间人攻击。")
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
                        Text("屏蔽后双方都无法向对方发送消息；可在此处随时解除。")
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
