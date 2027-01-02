import AppKit
import ApplicationServices

/// 无线触摸板鼠标模式所需的「辅助功能」权限状态与入口。
///
/// macOS 的 TCC 权限无法由程序自动授予，只能引导用户去系统设置手动打开开关：
/// - `request()` 触发系统引导弹窗（可跳到设置）；
/// - `openSettings()` 直接打开「隐私与安全性 → 辅助功能」面板。
@MainActor
final class TouchpadPermission: ObservableObject {
    static let shared = TouchpadPermission()

    @Published private(set) var accessibilityTrusted = false

    private init() {
        refresh()
    }

    func refresh() {
        accessibilityTrusted = AXIsProcessTrusted()
    }

    /// 弹出系统引导，让用户把 WebFilm 加入辅助功能。
    func request() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        accessibilityTrusted = AXIsProcessTrustedWithOptions(options)
    }

    /// 直接跳到「系统设置 → 隐私与安全性 → 辅助功能」。
    func openSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
        ]
        for candidate in candidates {
            guard let url = URL(string: candidate) else { continue }
            if NSWorkspace.shared.open(url) {
                return
            }
        }
    }
}
