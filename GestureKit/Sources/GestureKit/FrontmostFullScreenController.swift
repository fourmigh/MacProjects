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
        guard let app = frontmostApp() else { return .ignored }
        return apply(fullScreen, to: app)
    }

    /// 切换最前台应用窗口的全屏状态。
    @discardableResult
    public func toggleFrontmostWindowFullScreen() -> FrontmostFullScreenResult {
        guard let app = frontmostApp() else { return .ignored }
        let current = frontmostWindow(of: app)
            .flatMap { boolAttribute(Self.fullScreenAttribute, of: $0) } ?? false
        return apply(!current, to: app)
    }

    /// 当前最前台应用窗口是否处于全屏；无法读取时返回 nil。
    public func isFrontmostWindowFullScreen() -> Bool? {
        guard let app = frontmostApp(), let window = frontmostWindow(of: app) else { return nil }
        return boolAttribute(Self.fullScreenAttribute, of: window)
    }

    private func frontmostApp() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return nil }
        return app
    }

    private func apply(_ fullScreen: Bool, to app: NSRunningApplication) -> FrontmostFullScreenResult {
        if let window = frontmostWindow(of: app) {
            if let current = boolAttribute(Self.fullScreenAttribute, of: window),
               current == fullScreen {
                return .axSucceeded
            }
            var settable: DarwinBoolean = false
            let settableError = AXUIElementIsAttributeSettable(
                window,
                Self.fullScreenAttribute,
                &settable
            )
            if settableError == .success && settable.boolValue {
                let value: CFBoolean = fullScreen ? kCFBooleanTrue! : kCFBooleanFalse!
                let error = AXUIElementSetAttributeValue(
                    window,
                    Self.fullScreenAttribute,
                    value
                )
                if error == .success {
                    return .axSucceeded
                }
            }
        }
        sendToggleShortcut(to: app.processIdentifier)
        return .shortcutSent
    }

    /// 最前台应用的焦点窗口，依次尝试 AXFocusedWindow、AXMainWindow、AXWindows 第一个。
    private func frontmostWindow(of app: NSRunningApplication) -> AXUIElement? {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        if let window = elementAttribute(kAXFocusedWindowAttribute as CFString, of: axApp) {
            return window
        }
        if let window = elementAttribute(kAXMainWindowAttribute as CFString, of: axApp) {
            return window
        }
        if let value = copyAttribute(kAXWindowsAttribute as CFString, of: axApp),
           CFGetTypeID(value) == CFArrayGetTypeID() {
            let array = value as! CFArray
            if CFArrayGetCount(array) > 0, let pointer = CFArrayGetValueAtIndex(array, 0) {
                return Unmanaged<AXUIElement>.fromOpaque(pointer).takeUnretainedValue()
            }
        }
        return nil
    }

    private func copyAttribute(_ attribute: CFString, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute, &value)
        return error == .success ? value : nil
    }

    private func elementAttribute(_ attribute: CFString, of element: AXUIElement) -> AXUIElement? {
        guard let value = copyAttribute(attribute, of: element),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func boolAttribute(_ attribute: CFString, of element: AXUIElement) -> Bool? {
        guard let value = copyAttribute(attribute, of: element),
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue((value as! CFBoolean))
    }

    /// 兜底：向指定进程发送系统标准全屏快捷键 ⌃⌘F。
    private func sendToggleShortcut(to pid: pid_t) {
        let keyCode: CGKeyCode = 3 // F
        let flags: CGEventFlags = [.maskControl, .maskCommand]
        if let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true) {
            keyDown.flags = flags
            keyDown.postToPid(pid)
        }
        if let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) {
            keyUp.flags = flags
            keyUp.postToPid(pid)
        }
    }
}
