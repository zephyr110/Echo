import SwiftUI
import EchoKit

struct LoginView: View {
    enum Mode: Hashable { case login, register }
    enum Field: Hashable { case username, password, displayName }

    let engine: ChatEngine

    @State private var model = AppModel.shared
    @State private var mode: Mode = .login
    @State private var username = ""
    @State private var password = ""
    @State private var displayName = ""
    @State private var errorText: String?
    @State private var busy = false
    @State private var showServerEditor = false
    @FocusState private var focus: Field?

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()
            RadialGradient(
                colors: [Color.accentColor.opacity(0.14), Color.clear],
                center: .top,
                startRadius: 20,
                endRadius: 420
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 10) {
                        appIcon
                        Text("Echo")
                            .font(Theme.wordmark)
                        Text("简洁的移动即时通讯")
                            .font(Theme.listBody)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 36)

                    card

                    Button {
                        showServerEditor = true
                    } label: {
                        HStack(spacing: 4) {
                            Text("服务器：\(model.serverURLString)")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("更改服务器，当前 \(model.serverURLString)")

                    Text("身份密钥仅保存在本机，暂不支持多设备与密钥备份；重装或换机后旧会话不可恢复。")
                        .font(Theme.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: 360)
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onChange(of: mode) { _, _ in
            errorText = nil
            focus = .username
        }
        .sheet(isPresented: $showServerEditor) {
            ServerEditorView()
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
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .username)
                .submitLabel(.next)
                .onSubmit { focus = mode == .register ? .displayName : .password }
                .modifier(FieldChrome(focused: focus == .username))

            if mode == .register {
                TextField("显示名称（可选）", text: $displayName)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .displayName)
                    .submitLabel(.next)
                    .onSubmit { focus = .password }
                    .modifier(FieldChrome(focused: focus == .displayName))
            }

            SecureField("密码", text: $password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .password)
                .submitLabel(.go)
                .onSubmit { submit() }
                .modifier(FieldChrome(focused: focus == .password))

            if mode == .register {
                Text("用户名 3–20 位字母、数字或下划线；密码 6–72 位。")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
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
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                    Text(mode == .login ? "登录" : "创建账号")
                        .font(Theme.rowTitle)
                        .foregroundStyle(canSubmit || busy ? Color.white : Color.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    canSubmit || busy ? Color.accentColor : Color.secondary.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                )
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.12), value: canSubmit)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit || busy)
            .accessibilityLabel(mode == .login ? "登录" : "创建账号")
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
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

private struct FieldChrome: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        content
            .font(Theme.body)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                    .strokeBorder(focused ? Color.accentColor : Color(uiColor: .separator).opacity(0.6), lineWidth: focused ? 1.5 : 1)
            )
    }
}

/// 登录前切换服务器地址（登录后服务器不可变更，需先退出登录）
private struct ServerEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = AppModel.shared.serverURLString

    private var model: AppModel { AppModel.shared }

    private var trimmed: String {
        urlText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var valid: Bool {
        guard let url = URL(string: trimmed) else { return false }
        return ChatEngine.Config.isAllowedServerURL(url)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://127.0.0.1:4000", text: $urlText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    if !valid {
                        Text("远程服务器必须使用 https://（本机可使用 http://127.0.0.1）")
                            .font(Theme.caption)
                            .foregroundStyle(.red)
                    }
                    Text("当前：\(model.serverURLString)")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("服务器地址").cardEdgeAligned()
                }
            }
            .navigationTitle("服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        model.switchServer(trimmed)
                        dismiss()
                    }
                    .disabled(!valid || trimmed == model.serverURLString)
                }
            }
        }
    }
}
