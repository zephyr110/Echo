import SwiftUI
import AppKit
import EchoKit

struct LoginView: View {
    enum Mode: Hashable { case login, register }
    enum Field: Hashable { case username, password, displayName }

    let engine: ChatEngine

    @Environment(\.openSettings) private var openSettings
    @State private var mode: Mode = .login
    @State private var username = ""
    @State private var password = ""
    @State private var displayName = ""
    @State private var errorText: String?
    @State private var busy = false
    @State private var submitHovering = false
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

            VStack(spacing: 20) {
                VStack(spacing: 10) {
                    appIcon
                    Text("Echo")
                        .font(Theme.wordmark)
                    Text("简洁的桌面即时通讯")
                        .font(Theme.secondary)
                        .foregroundStyle(.secondary)
                }

                card

                HStack(spacing: 4) {
                    Text("服务器：\(AppModel.shared.serverURLString)")
                        .foregroundStyle(.secondary)
                    Button("更改服务器…") {
                        NSApp.activate(ignoringOtherApps: true)
                        openSettings()
                    }
                    .buttonStyle(.link)
                }
                .font(Theme.caption)

                // 显式换行，避免「换机」被拆到两行
                Text("身份密钥仅保存在本机，暂不支持多设备与密钥备份；\n重装或换机后旧会话不可恢复。")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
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
        RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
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
            .controlSize(.large)
            .labelsHidden()

            TextField("用户名", text: $username)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(fieldChrome(.username))
                .focused($focus, equals: .username)
                .onSubmit { focus = mode == .register ? .displayName : .password }

            if mode == .register {
                TextField("显示名称（可选）", text: $displayName)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .background(fieldChrome(.displayName))
                    .focused($focus, equals: .displayName)
                    .onSubmit { focus = .password }
            }

            SecureField("密码", text: $password)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(fieldChrome(.password))
                .focused($focus, equals: .password)
                .onSubmit { submit() }

            if mode == .register {
                Text("用户名 3–20 位字母、数字或下划线；密码 6–72 位。")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button(action: submit) {
                HStack(spacing: 6) {
                    if busy {
                        ProgressView().controlSize(.small).tint(.white)
                    }
                    Text(mode == .login ? "登录" : "创建账号")
                        .font(Theme.bodyEmphasis)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(
                    Color.accentColor.opacity(canSubmit && !busy ? 1 : 0.4),
                    in: RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                )
                .opacity(canSubmit && !busy && submitHovering ? 0.9 : 1)
                .animation(.easeOut(duration: 0.12), value: canSubmit)
            }
            .buttonStyle(.plain)
            .onHover { submitHovering = $0 }
            .disabled(!canSubmit || busy)
            .keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(.separator.opacity(0.5), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.08), radius: 16, y: 6)
        .animation(.default, value: mode)
    }

    /// 输入框统一外观：与主界面输入区同色同圆角，聚焦时用 accent 描边替代系统焦点环
    private func fieldChrome(_ field: Field) -> some View {
        let focused = focus == field
        return RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
            .fill(Color(nsColor: .textBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                    .strokeBorder(
                        focused ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.6),
                        lineWidth: focused ? 1.5 : 1
                    )
            )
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
