import SwiftUI
import AppKit
import EchoKit

struct ProfileView: View {
    enum Mode {
        case selfProfile
        case contact(UserPublic)
    }

    let engine: ChatEngine
    let mode: Mode

    @Environment(\.dismiss) private var dismiss
    @State private var displayName = ""
    @State private var signature = ""
    @State private var saving = false
    @State private var errorText: String?
    @State private var safetyNumber: String?
    @State private var safetyError: String?
    @State private var copiedSafetyNumber = false
    @State private var confirmLogout = false

    private var isSelf: Bool {
        if case .selfProfile = mode { return true }
        return false
    }

    private var user: UserPublic? {
        switch mode {
        case .selfProfile: return engine.me
        case .contact(let user): return user
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            AvatarView(name: user?.displayName ?? "", id: user?.id ?? "", online: user?.online, size: 64)
            VStack(spacing: 3) {
                Text(user?.displayName ?? "")
                    .font(.title3.weight(.semibold))
                Text("@\(user?.username ?? "")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if isSelf {
                selfForm
            } else {
                contactInfo
            }
        }
        .padding(24)
        .frame(width: 340)
        .onAppear {
            displayName = user?.displayName ?? ""
            signature = user?.signature ?? ""
            loadSafetyNumber()
        }
        .confirmationDialog("退出当前账号？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                dismiss()
                Task { @MainActor in await AppModel.shared.logout() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机的消息与本地缓存将被清除；加密身份保留在本机，重新登录后安全码不变。")
        }
    }

    private var selfForm: some View {
        VStack(spacing: 10) {
            TextField("显示名称", text: $displayName)
                .textFieldStyle(.roundedBorder)
            TextField("签名", text: $signature)
                .textFieldStyle(.roundedBorder)
            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("退出登录") { confirmLogout = true }
                    .buttonStyle(.bordered)
                    .tint(.red)
                Spacer()
                Button(saving ? "保存中…" : "保存") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(saving || !isDirty)
            }
        }
    }

    private var contactInfo: some View {
        VStack(spacing: 10) {
            if let signature = user?.signature, !signature.isEmpty {
                Text(signature)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                Text("消息已端到端加密")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05), in: Capsule())

            safetySection

            HStack {
                Button(blocked ? "解除屏蔽" : "屏蔽此联系人", role: blocked ? nil : .destructive) {
                    toggleBlock()
                }
                .buttonStyle(.bordered)
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
    }

    @ViewBuilder
    private var safetySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("安全码")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let safetyNumber {
                Text(Self.grouped(safetyNumber))
                    .font(.system(size: 12, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)
                    .padding(8)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityLabel("安全码 \(safetyNumber)")
                Button(copiedSafetyNumber ? "已复制" : "复制安全码") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(safetyNumber, forType: .string)
                    copiedSafetyNumber = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Text(safetyError ?? "发送一条消息后可查看安全码")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("与对方当面或通过其他可信渠道核对，一致则未被中间人攻击。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var blocked: Bool {
        guard let userId = user?.id else { return false }
        return engine.blockedUserIds.contains(userId)
    }

    private func loadSafetyNumber() {
        guard case .contact(let contact) = mode else { return }
        do {
            safetyNumber = try engine.safetyNumber(for: contact.id)
        } catch {
            safetyError = error.localizedDescription
        }
    }

    private func toggleBlock() {
        guard let userId = user?.id else { return }
        Task { @MainActor in
            if blocked {
                try? await engine.unblock(userId: userId)
            } else {
                try? await engine.block(userId: userId)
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

    private var isDirty: Bool {
        let name = displayName.trimmingCharacters(in: .whitespaces)
        let nameChanged = !name.isEmpty && name != (user?.displayName ?? "")
        return nameChanged || signature != (user?.signature ?? "")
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
