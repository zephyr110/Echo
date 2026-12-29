import SwiftUI
import EchoKit

struct SettingsView: View {
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("notificationPreview") private var notificationPreview = false
    @State private var serverURLText = AppModel.shared.serverURLString

    private var model: AppModel { AppModel.shared }

    var body: some View {
        Form {
            Section("外观") {
                Picker("外观", selection: $appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Section("通知") {
                Toggle("在通知中显示消息内容", isOn: $notificationPreview)
                Text("关闭时仅在通知中提示「新消息」。")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
            }

            Section("服务器") {
                TextField("服务器地址", text: $serverURLText)
                    .textFieldStyle(.roundedBorder)
                    .disabled(model.isLoggedIn)
                HStack {
                    Text(model.isLoggedIn ? "退出登录后可切换服务器" : "当前：\(model.serverURLString)")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("应用并重新连接") {
                        model.switchServer(serverURLText)
                    }
                    .disabled(model.isLoggedIn || !serverURLValid || serverURLText == model.serverURLString)
                }
                if !serverURLValid {
                    Text("远程服务器必须使用 https://（本机可使用 http://127.0.0.1）")
                        .font(Theme.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("隐私与屏蔽") {
                let blocked = blockedUsers
                if blocked.isEmpty {
                    Text("未屏蔽任何联系人")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(blocked, id: \.self) { userId in
                        HStack {
                            Text(model.engine?.contacts.first { $0.id == userId }?.displayName ?? userId)
                            Spacer()
                            Button("解除屏蔽") {
                                guard let engine = model.engine else { return }
                                Task { try? await engine.unblock(userId: userId) }
                            }
                            .controlSize(.small)
                        }
                    }
                }
                Text("屏蔽后双方都无法向对方发送消息；可在聊天中随时解除。")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
            }

            Section("关于") {
                LabeledContent("版本", value: Self.version)
                LabeledContent("协议", value: "Echo 协议 v\(EchoProtocol.version)")
                LabeledContent("开源许可", value: "MIT")
                Text("消息与文件在离开本机前加密（Olm / vodozemac + AES-256-GCM），服务器只保存密文。")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("身份密钥仅保存在本机，暂不支持多设备与密钥备份；重装或换机后旧会话不可恢复。")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 520)
    }

    private var blockedUsers: [String] {
        guard let engine = model.engine else { return [] }
        return engine.blockedUserIds.sorted()
    }

    private var serverURLValid: Bool {
        guard let url = URL(string: serverURLText.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return ChatEngine.Config.isAllowedServerURL(url)
    }

    private static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }
}
