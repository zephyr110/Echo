import SwiftUI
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
        }
        .confirmationDialog("退出当前账号？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                dismiss()
                Task { @MainActor in await engine.logout() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机的消息与密钥将被清除。")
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
            Button("关闭") { dismiss() }
                .buttonStyle(.bordered)
                .padding(.top, 4)
        }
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
