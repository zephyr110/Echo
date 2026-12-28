import SwiftUI
import EchoKit

struct LoginView: View {
    enum Mode: Hashable { case login, register }
    enum Field: Hashable { case username, password, displayName }

    let engine: ChatEngine

    @State private var mode: Mode = .login
    @State private var username = ""
    @State private var password = ""
    @State private var displayName = ""
    @State private var errorText: String?
    @State private var busy = false
    @FocusState private var focus: Field?

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()
            RadialGradient(
                colors: [Color.accentColor.opacity(0.14), Color.clear],
                center: .top,
                startRadius: 20,
                endRadius: 420
            )
            .ignoresSafeArea()

            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    appIcon
                    Text("Echo")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                    Text("端到端加密的桌面即时通讯")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                card

                Text("服务器：\(AppModel.shared.serverURLString)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)

                Text("身份密钥仅保存在本机，暂不支持多设备与密钥备份；重装或换机后旧会话不可恢复。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 340)
            .padding(40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { focus = .username }
        .onChange(of: mode) { _, _ in
            errorText = nil
            focus = .username
        }
    }

    private var appIcon: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(LinearGradient(colors: [.accentColor, .accentColor.opacity(0.72)], startPoint: .top, endPoint: .bottom))
            .frame(width: 72, height: 72)
            .overlay {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.white)
            }
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            .accessibilityHidden(true)
    }

    private var card: some View {
        VStack(spacing: 12) {
            Picker("模式", selection: $mode) {
                Text("登录").tag(Mode.login)
                Text("注册").tag(Mode.register)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            TextField("用户名", text: $username)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($focus, equals: .username)
                .onSubmit { focus = mode == .register ? .displayName : .password }

            if mode == .register {
                TextField("显示名称（可选）", text: $displayName)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .focused($focus, equals: .displayName)
                    .onSubmit { focus = .password }
            }

            SecureField("密码", text: $password)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($focus, equals: .password)
                .onSubmit { submit() }

            if mode == .register {
                Text("用户名 3–20 位字母、数字或下划线；密码 6–72 位。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button(action: submit) {
                HStack(spacing: 6) {
                    if busy {
                        ProgressView().controlSize(.small)
                    }
                    Text(mode == .login ? "登录" : "创建账号")
                        .fontWeight(.medium)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!canSubmit || busy)
            .keyboardShortcut(.defaultAction)
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.separator.opacity(0.5), lineWidth: 1)
        )
        .animation(.default, value: mode)
    }

    private var canSubmit: Bool {
        let passwordBytes = password.utf8.count
        return username.trimmingCharacters(in: .whitespaces).count >= 3
            && passwordBytes >= 6 && passwordBytes <= 72
    }

    private func submit() {
        guard canSubmit, !busy else { return }
        errorText = nil
        busy = true
        let name = username.trimmingCharacters(in: .whitespaces)
        let secret = password
        let display = displayName.trimmingCharacters(in: .whitespaces)
        let isRegister = mode == .register
        Task { @MainActor in
            defer { busy = false }
            do {
                if isRegister {
                    try await engine.register(username: name, password: secret, displayName: display.isEmpty ? nil : display)
                } else {
                    try await engine.login(username: name, password: secret)
                }
            } catch {
                errorText = Self.describe(error)
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        if let server = error as? ServerError { return server.message }
        if error is URLError { return "无法连接服务器，请检查网络或服务器地址" }
        return error.localizedDescription
    }
}
