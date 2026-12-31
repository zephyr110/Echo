import SwiftUI
import EchoKit

/// 「更多」页：资料封面卡 + 快捷方式磁贴 + 轻工具设置列表（参考深色卡片设计）
struct MeView: View {
    let engine: ChatEngine
    var openChat: (String) -> Void = { _ in }
    var openFiles: () -> Void = {}

    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("notificationPreview") private var notificationPreview = false

    @State private var confirmLogout = false
    @State private var showProfileEdit = false
    @State private var showAddFriend = false
    @State private var showNewChat = false
    @State private var showMyCard = false
    @State private var showBlocked = false
    @State private var showAbout = false
    @State private var showFavorites = false
    @State private var showPhotos = false
    @State private var didApplyDebugHook = false

    private var model: AppModel { AppModel.shared }
    private var me: UserPublic? { engine.me }

    var body: some View {
        List {
            Section {
                Button {
                    showProfileEdit = true
                } label: {
                    profileCard
                }
                .buttonStyle(.plain)
                // 贴齐分组卡左右边缘（默认 16pt 内边距会让封面卡比下面的列表卡窄一截）
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            Section {
                HStack(spacing: 10) {
                    QuickTile(title: "添加好友", systemImage: "person.badge.plus", tint: .green) {
                        showAddFriend = true
                    }
                    QuickTile(title: "新建会话", systemImage: "square.and.pencil", tint: .blue) {
                        showNewChat = true
                    }
                    QuickTile(title: "我的名片", systemImage: "person.text.rectangle", tint: .purple) {
                        showMyCard = true
                    }
                    QuickTile(title: "文件", systemImage: "folder", tint: .orange) {
                        openFiles()
                    }
                }
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } header: {
                Text("快捷方式").cardEdgeAligned()
            }

            Section {
                Menu {
                    Picker("外观", selection: $appearance) {
                        Text("跟随系统").tag("system")
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                    }
                } label: {
                    HStack(spacing: 12) {
                        RowIcon(systemName: "circle.lefthalf.filled", tint: .blue)
                        Text("外观")
                            .font(Theme.listBody)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text(appearanceLabel)
                            .font(Theme.listBody)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)

                Toggle(isOn: $notificationPreview) {
                    HStack(spacing: 12) {
                        RowIcon(systemName: "bell.badge.fill", tint: .orange)
                        Text("通知预览")
                            .font(Theme.listBody)
                    }
                }

                SettingsLinkRow(
                    icon: "star.fill",
                    tint: .yellow,
                    title: "收藏",
                    value: favoritesCount == 0 ? "无" : "\(favoritesCount) 条"
                ) {
                    showFavorites = true
                }

                SettingsLinkRow(
                    icon: "photo.on.rectangle.angled",
                    tint: .pink,
                    title: "相册",
                    value: photoCount == 0 ? "无" : "\(photoCount) 张"
                ) {
                    showPhotos = true
                }

                SettingsLinkRow(
                    icon: "hand.raised.fill",
                    tint: .red,
                    title: "屏蔽名单",
                    value: blockedCount == 0 ? "无" : "\(blockedCount) 人"
                ) {
                    showBlocked = true
                }

                SettingsRow(
                    icon: "server.rack",
                    tint: .teal,
                    title: "服务器",
                    value: model.serverURLString
                )

                SettingsLinkRow(icon: "info.circle.fill", tint: .gray, title: "关于", value: "v\(Self.version)") {
                    showAbout = true
                }
            } header: {
                Text("轻工具").cardEdgeAligned()
            } footer: {
                Text("开启「通知预览」时通知会显示消息内容，关闭时仅提示「新消息」。").cardEdgeAligned()
            }

            Section {
                Button("退出登录…", role: .destructive) {
                    confirmLogout = true
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("更多")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showProfileEdit = true
                    } label: {
                        Label("编辑资料", systemImage: "person.crop.circle")
                    }
                    Button(role: .destructive) {
                        confirmLogout = true
                    } label: {
                        Label("退出登录…", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 18))
                }
                .tint(.primary)
                .accessibilityLabel("更多操作")
            }
        }
        .navigationDestination(isPresented: $showProfileEdit) {
            ProfileEditView(engine: engine)
        }
        .navigationDestination(isPresented: $showBlocked) {
            BlockedListView(engine: engine)
        }
        .navigationDestination(isPresented: $showAbout) {
            AboutView()
        }
        .navigationDestination(isPresented: $showFavorites) {
            FavoritesView(engine: engine, openChat: openChat)
        }
        .navigationDestination(isPresented: $showPhotos) {
            PhotosView(engine: engine)
        }
        .sheet(isPresented: $showAddFriend) {
            AddFriendSheet(engine: engine)
        }
        .sheet(isPresented: $showMyCard) {
            MyCardSheet(engine: engine)
        }
        .sheet(isPresented: $showNewChat) {
            NewChatSheet(engine: engine) { peerId in
                showNewChat = false
                openChat(peerId)
            }
        }
        .confirmationDialog("退出当前账号？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                Task { await AppModel.shared.logout() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机的消息与本地缓存将被清除；加密身份保留在本机，重新登录后安全码不变。")
        }
        .onAppear {
            guard !didApplyDebugHook else { return }
            didApplyDebugHook = true
            if DebugHooks.openProfileEdit { showProfileEdit = true }
            if DebugHooks.openMyCard { showMyCard = true }
            if DebugHooks.openNewChat { showNewChat = true }
            if DebugHooks.openBlocked { showBlocked = true }
            if DebugHooks.openAbout { showAbout = true }
            if DebugHooks.openFavorites { showFavorites = true }
            if DebugHooks.openPhotos { showPhotos = true }
        }
    }

    private var blockedCount: Int {
        engine.blockedUserIds.count
    }

    private var favoritesCount: Int {
        engine.favorites.count
    }

    private var photoCount: Int {
        engine.messagesByPeer.values.reduce(0) { total, messages in
            total + messages.filter { $0.payload.kind == "image" && $0.payload.file != nil }.count
        }
    }

    private var appearanceLabel: String {
        switch appearance {
        case "light": return "浅色"
        case "dark": return "深色"
        default: return "跟随系统"
        }
    }

    /// 资料封面卡：头像色渐变封面 + 头像 + 昵称/用户名/签名；点按进入编辑资料
    private var profileCard: some View {
        let seed = (me?.id).flatMap { $0.isEmpty ? nil : $0 } ?? (me?.displayName ?? "echo")
        let base = Theme.avatarColor(seed: seed)
        return HStack(spacing: 14) {
            AvatarView(name: me?.displayName ?? "", id: me?.id ?? "", avatar: me?.avatar, size: 66)
                .overlay(
                    RoundedRectangle(cornerRadius: AvatarView.cornerRadius(for: 66), style: .continuous)
                        .strokeBorder(.white.opacity(0.9), lineWidth: 2)
                )
            VStack(alignment: .leading, spacing: 3) {
                Text(me?.displayName ?? "未登录")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("@\(me?.username ?? "")")
                    .font(Theme.secondary)
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
                if let signature = me?.signature, !signature.isEmpty {
                    Text(signature)
                        .font(Theme.secondary)
                        .foregroundStyle(.white.opacity(0.74))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                LinearGradient(
                    colors: [base.mix(with: .white, by: 0.10), base.mix(with: .black, by: 0.18)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Circle()
                    .fill(.white.opacity(0.14))
                    .frame(width: 160, height: 160)
                    .blur(radius: 24)
                    .offset(x: 110, y: -50)
                Circle()
                    .fill(.black.opacity(0.10))
                    .frame(width: 150, height: 150)
                    .blur(radius: 30)
                    .offset(x: -130, y: 60)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(me?.displayName ?? "")，点按编辑资料")
    }

    private static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }
}

/// 设置列表行：彩色图标 + 标题（+ 副标题）+ 右侧值；用于「轻工具」卡片
private struct SettingsRow: View {
    let icon: String
    let tint: Color
    let title: String
    var value: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            RowIcon(systemName: icon, tint: tint)
            Text(title)
                .font(Theme.listBody)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(Theme.listBody)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

/// 可点按进入子页的设置行（带 chevron）；主栈是 [String] path，不能用 NavigationLink(value:) 压入别的类型
private struct SettingsLinkRow: View {
    let icon: String
    let tint: Color
    let title: String
    var value: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SettingsRow(icon: icon, tint: tint, title: title, value: value)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 屏蔽名单：查看并解除屏蔽（从「更多」页或联系人页进入）
struct BlockedListView: View {
    let engine: ChatEngine
    @State private var errorText: String?

    private var blockedIds: [String] {
        engine.blockedUserIds.sorted()
    }

    var body: some View {
        List {
            if let errorText {
                Text(errorText)
                    .font(Theme.caption)
                    .foregroundStyle(.red)
            }
            Section {
                ForEach(blockedIds, id: \.self) { userId in
                    let contact = engine.contacts.first { $0.id == userId }
                    HStack(spacing: 12) {
                        AvatarView(name: contact?.displayName ?? userId, id: userId, avatar: contact?.avatar, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(contact == nil ? userId : engine.displayName(for: userId))
                                .font(Theme.rowTitle)
                                .lineLimit(1)
                            if let contact {
                                Text("@\(contact.username)")
                                    .font(Theme.secondary)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        Button("解除屏蔽") {
                            Task { @MainActor in
                                do {
                                    try await engine.unblock(userId: userId)
                                    errorText = nil
                                } catch {
                                    errorText = error.localizedDescription
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
            } footer: {
                // 空列表时 section 仍会渲染 footer，跑到屏幕顶部很突兀
                if !blockedIds.isEmpty {
                    Text("屏蔽后双方都无法向对方发送消息；可在此处随时解除。").cardEdgeAligned()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("屏蔽名单")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if blockedIds.isEmpty {
                ContentUnavailableView {
                    Label("未屏蔽任何人", systemImage: "hand.raised")
                } description: {
                    Text("在联系人资料页可屏蔽对方")
                }
            }
        }
    }
}

/// 关于：版本、协议与加密说明
struct AboutView: View {
    var body: some View {
        List {
            Section {
                LabeledContent("版本", value: Self.version)
                LabeledContent("协议", value: "v\(EchoProtocol.version)")
                LabeledContent("开源许可", value: "MIT")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("消息与文件在离开本机前加密（Olm / vodozemac + AES-256-GCM），服务器只保存密文。")
                    Text("身份密钥仅保存在本机，暂不支持多设备与密钥备份；重装或换机后旧会话不可恢复。")
                }
                .cardEdgeAligned()
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }
}
