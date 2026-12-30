import AppKit
import ApplicationServices

/// 切换最前台应用窗口全屏的结果。
public enum FrontmostFullScreenResult: Equatable, Sendable {
    /// 已通过辅助功能（AXUIElement）设置 AXFullScreen。
    case axSucceeded
    /// 辅助功能设置失败，已兜底发送 ⌃⌘F。
    case shortcutSent
    /// 没有可操作的前台应用（例如当前应用自身在前台）。
    case ignored
}

/// 控制最前台应用窗口的全屏状态。
/// 优先通过辅助功能 API 设置窗口的 `AXFullScreen` 属性，失败时兜底向前台应用发送 ⌃⌘F。
@MainActor
public final class FrontmostFullScreenController {
    private static let fullScreenAttribute = "AXFullScreen" as CFString

    public init() {}

    /// 设置最前台应用窗口的全屏状态。`fullScreen` 为 true 表示进入全屏，false 表示退出全屏。
    @discardableResult
    public func setFrontmostWindowFullScreen(_ fullScreen: Bool) -> FrontmostFullScreenResult {
        guard let app = FrontmostAX.frontmostApp() else { return .ignored }
        return apply(fullScreen, to: app)
    }

    /// 切换最前台应用窗口的全屏状态。
    @discardableResult
    public func toggleFrontmostWindowFullScreen() -> FrontmostFullScreenResult {
        guard let app = FrontmostAX.frontmostApp() else { return .ignored }
        let current = FrontmostAX.frontmostWindow(of: app)
            .flatMap { FrontmostAX.boolAttribute(Self.fullScreenAttribute, of: $0) } ?? false
        return apply(!current, to: app)
    }

    /// 当前最前台应用窗口是否处于全屏；无法读取时返回 nil。
    public func isFrontmostWindowFullScreen() -> Bool? {
        guard let app = FrontmostAX.frontmostApp(),
              let window = FrontmostAX.frontmostWindow(of: app) else { return nil }
        return FrontmostAX.boolAttribute(Self.fullScreenAttribute, of: window)
    }

    private func apply(_ fullScreen: Bool, to app: NSRunningApplication) -> FrontmostFullScreenResult {
        if let window = FrontmostAX.frontmostWindow(of: app) {
            if let current = FrontmostAX.boolAttribute(Self.fullScreenAttribute, of: window),
               current == fullScreen {
                return .axSucceeded
            }
            if FrontmostAX.setBoolAttribute(fullScreen, attribute: Self.fullScreenAttribute, of: window) {
                return .axSucceeded
            }
        }
        // ⌃⌘F
        FrontmostAX.sendShortcut(keyCode: 3, flags: [.maskControl, .maskCommand], to: app.processIdentifier)
        return .shortcutSent
    }
}
