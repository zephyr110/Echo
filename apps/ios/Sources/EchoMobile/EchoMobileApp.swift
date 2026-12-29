import SwiftUI

@main
struct EchoMobileApp: App {
    init() {
        // 通知 delegate 必须在启动完成前就位（App.init 在 didFinishLaunching 内执行），
        // 否则冷启动点按通知的首个响应会被投递到空 delegate 而丢失
        AppModel.shared.activateNotificationsIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
