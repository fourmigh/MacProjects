import AppKit
import SwiftUI
import PlayerKit
import GestureKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct WebFilmApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        PlayerStrings.lookup = { key, fallback in L10n.L(key, fallback) }
        // 播放器内三指上滑：宿主覆盖为关闭播放器会话，窗口保持打开。
        PlayerHost.shared.gestureActionOverride = { action in
            guard action == .closeWindow else { return false }
            PlayerHost.shared.close()
            return true
        }
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .defaultSize(width: 1180, height: 780)
    }
}
