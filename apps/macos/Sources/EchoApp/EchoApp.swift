import SwiftUI
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.stopSidecar()
    }
}

@main
struct EchoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1120, height: 760)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .commands { EchoCommands() }

        Settings {
            SettingsView()
        }
    }
}

struct EchoCommands: Commands {
    @AppStorage("appearance") private var appearance = "system"

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建会话") {
                NotificationCenter.default.post(name: .echoNewChat, object: nil)
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("添加联系人") {
                NotificationCenter.default.post(name: .echoAddContact, object: nil)
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandMenu("显示") {
            Button("会话") {
                NotificationCenter.default.post(name: .echoSelectTab, object: SidebarTab.chats)
            }
            .keyboardShortcut("1", modifiers: .command)

            Button("联系人") {
                NotificationCenter.default.post(name: .echoSelectTab, object: SidebarTab.contacts)
            }
            .keyboardShortcut("2", modifiers: .command)

            Button("文件") {
                NotificationCenter.default.post(name: .echoSelectTab, object: SidebarTab.files)
            }
            .keyboardShortcut("3", modifiers: .command)

            Divider()

            Button("搜索") {
                NotificationCenter.default.post(name: .echoFocusSearch, object: nil)
            }
            .keyboardShortcut("f", modifiers: .command)

            Divider()

            Picker("外观", selection: $appearance) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("深色").tag("dark")
            }
        }
    }
}
