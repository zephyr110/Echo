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
            }

            Section("通知") {
                Toggle("在通知中显示消息内容", isOn: $notificationPreview)
                Text("关闭时仅在通知中提示「新消息」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("服务器") {
                TextField("服务器地址", text: $serverURLText)
                    .textFieldStyle(.roundedBorder)
                    .disabled(model.isLoggedIn)
                HStack {
                    Text(model.isLoggedIn ? "退出登录后可切换服务器" : "当前：\(model.serverURLString)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("应用并重新连接") {
                        model.switchServer(serverURLText)
                    }
                    .disabled(model.isLoggedIn || serverURLText == model.serverURLString)
                }
            }

            Section("关于") {
                LabeledContent("版本", value: Self.version)
                LabeledContent("协议", value: "Echo 协议 v\(EchoProtocol.version)")
                Text("消息与文件在离开本机前加密（Olm / vodozemac + AES-256-GCM），服务器只保存密文。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 440)
    }

    private static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }
}
