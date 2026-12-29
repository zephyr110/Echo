import SwiftUI
import EchoKit

/// 「我」页：资料入口 + 外观/通知/服务器/屏蔽名单/关于 + 退出登录（对应 macOS 设置窗口与资料面板）
struct MeView: View {
    let engine: ChatEngine

    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("notificationPreview") private var notificationPreview = false
    @State private var confirmLogout = false
    @State private var blockErrorText: String?

    private var model: AppModel { AppModel.shared }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    ProfileEditView(engine: engine)
                } label: {
                    HStack(spacing: 14) {
                        AvatarView(
                            name: engine.me?.displayName ?? "",
                            id: engine.me?.id ?? "",
                            online: engine.phase == .synced,
                            size: 56
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(engine.me?.displayName ?? "")
                                .font(.system(size: 18, weight: .semibold))
                                .lineLimit(1)
                            Text("@\(engine.me?.username ?? "")")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if let signature = engine.me?.signature, !signature.isEmpty {
                                Text(signature)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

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
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("服务器") {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.serverURLString)
                        .font(.system(size: 15))
                        .textSelection(.enabled)
                        .lineLimit(2)
                    Text("退出登录后可切换服务器")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("隐私与屏蔽") {
                let blocked = blockedUsers
                if blocked.isEmpty {
                    Text("未屏蔽任何联系人")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(blocked, id: \.self) { userId in
                        HStack {
                            Text(engine.contacts.first { $0.id == userId }?.displayName ?? userId)
                            Spacer()
                            Button("解除屏蔽") {
                                Task { @MainActor in
                                    do {
                                        try await engine.unblock(userId: userId)
                                        blockErrorText = nil
                                    } catch {
                                        blockErrorText = error.localizedDescription
                                    }
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
                if let blockErrorText {
                    Text(blockErrorText)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Text("屏蔽后双方都无法向对方发送消息；可在聊天中随时解除。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("关于") {
                LabeledContent("版本", value: Self.version)
                LabeledContent("协议", value: "Echo 协议 v\(EchoProtocol.version)")
                LabeledContent("开源许可", value: "MIT")
                Text("消息与文件在离开本机前加密（Olm / vodozemac + AES-256-GCM），服务器只保存密文。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("身份密钥仅保存在本机，暂不支持多设备与密钥备份；重装或换机后旧会话不可恢复。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("退出登录…", role: .destructive) {
                    confirmLogout = true
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("我")
        .confirmationDialog("退出当前账号？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                Task { await AppModel.shared.logout() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机的消息与本地缓存将被清除；加密身份保留在本机，重新登录后安全码不变。")
        }
    }

    private var blockedUsers: [String] {
        engine.blockedUserIds.sorted()
    }

    private static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }
}
