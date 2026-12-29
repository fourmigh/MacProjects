import AppKit
import ApplicationServices
import CoreGraphics

/// 全局手势相关权限状态。
public struct GesturePermissionStatus: Equatable, Sendable {
    public let accessibilityGranted: Bool
    public let inputMonitoringGranted: Bool

    public var allGranted: Bool { accessibilityGranted && inputMonitoringGranted }

    public init(accessibilityGranted: Bool, inputMonitoringGranted: Bool) {
        self.accessibilityGranted = accessibilityGranted
        self.inputMonitoringGranted = inputMonitoringGranted
    }
}

/// 辅助功能与输入监控权限的检查、申请和跳转系统设置。
public enum GesturePermissions {
    public static func currentStatus() -> GesturePermissionStatus {
        GesturePermissionStatus(
            accessibilityGranted: AXIsProcessTrusted(),
            inputMonitoringGranted: CGPreflightListenEventAccess()
        )
    }

    /// 申请辅助功能权限（会弹出系统授权提示，并把应用加入系统设置列表）。
    @discardableResult
    public static func requestAccessibilityPrompt() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// 申请输入监控权限（会弹出系统授权提示，并把应用加入系统设置列表）。
    @discardableResult
    public static func requestInputMonitoringPrompt() -> Bool {
        CGRequestListenEventAccess()
    }

    public static func openAccessibilitySettings() {
        openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    public static func openInputMonitoringSettings() {
        openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    }

    private static func openSettings(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}
