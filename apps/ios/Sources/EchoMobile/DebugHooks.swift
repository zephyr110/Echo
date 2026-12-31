import Foundation

/// 仅 DEBUG 构建读取的启动参数，用于 headless 截图验证各界面（release 构建恒为 nil/false）：
/// `simctl launch <udid> studio.echo.mobile -uitestTab contacts -uitestPeer <id> -uitestOpenProfile YES -uitestSend 你好`
enum DebugHooks {
    /// 初始选中的 tab：chats / contacts / files / me
    static var initialTab: MainTab? {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "uitestTab") {
        case "chats": return .chats
        case "contacts": return .contacts
        case "files": return .files
        case "me": return .me
        default: return nil
        }
        #else
        return nil
        #endif
    }

    /// 启动后直接打开某个会话
    static var initialPeer: String? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "uitestPeer")
        #else
        nil
        #endif
    }

    /// 聊天页出现时自动弹出联系人资料（安全码）面板
    static var openProfile: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "uitestOpenProfile")
        #else
        false
        #endif
    }

    /// 聊天页出现时自动向该会话发送一条文本，验证 iOS → 服务端发送链路
    static var autoSendText: String? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "uitestSend")
        #else
        nil
        #endif
    }

    /// 联系人页启动后自动弹出「添加好友」并预填该查询词
    static var addFriendQuery: String? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "uitestAddFriend")
        #else
        nil
        #endif
    }

    /// 「更多」页启动后自动进入编辑资料
    static var openProfileEdit: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "uitestOpenProfileEdit")
        #else
        false
        #endif
    }

    /// 联系人资料页出现时自动弹出备注编辑
    static var openRemarkEditor: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "uitestRemarkEditor")
        #else
        false
        #endif
    }

    /// 启动时为该联系人写入本地备注（配合 uitestRemarkText），用于截图核对备注显示
    static var remarkPeer: String? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "uitestRemarkPeer")
        #else
        nil
        #endif
    }

    static var remarkText: String? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "uitestRemarkText")
        #else
        nil
        #endif
    }

    /// 「更多」页启动后自动打开 我的名片 / 新建会话 / 屏蔽名单 / 关于（截图核对子页用）
    static var openMyCard: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "uitestOpenMyCard")
        #else
        false
        #endif
    }

    static var openNewChat: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "uitestOpenNewChat")
        #else
        false
        #endif
    }

    static var openBlocked: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "uitestOpenBlocked")
        #else
        false
        #endif
    }

    static var openAbout: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "uitestOpenAbout")
        #else
        false
        #endif
    }

    /// 聊天页启动后自动弹出「发起群聊」面板
    static var openCreateGroup: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "uitestOpenCreateGroup")
        #else
        false
        #endif
    }
}
