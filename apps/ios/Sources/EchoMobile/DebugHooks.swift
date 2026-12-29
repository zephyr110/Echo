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
}
