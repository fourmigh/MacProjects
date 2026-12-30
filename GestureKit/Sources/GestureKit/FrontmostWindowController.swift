import AppKit
import ApplicationServices

/// 操作最前台应用窗口的结果。
public enum FrontmostWindowActionResult: Equatable, Sendable {
    /// 已通过辅助功能（AXUIElement）完成操作。
    case axSucceeded
    /// 辅助功能操作失败，已兜底发送系统快捷键。
    case shortcutSent
    /// 没有可操作的前台应用（例如当前应用自身在前台）。
    case ignored
}

/// 最前台应用窗口的辅助功能操作：最小化（AXMinimized，失败兜底 ⌘M）与关闭（点击关闭按钮，失败兜底 ⌘W）。
@MainActor
public final class FrontmostWindowController {
    private static let minimizedAttribute = "AXMinimized" as CFString

    public init() {}

    @discardableResult
    public func minimizeFrontmostWindow() -> FrontmostWindowActionResult {
        guard let app = FrontmostAX.frontmostApp() else { return .ignored }
        if let window = FrontmostAX.frontmostWindow(of: app) {
            if let minimized = FrontmostAX.boolAttribute(Self.minimizedAttribute, of: window), minimized {
                return .axSucceeded
            }
            if FrontmostAX.setBoolAttribute(true, attribute: Self.minimizedAttribute, of: window) {
                return .axSucceeded
            }
        }
        // ⌘M
        FrontmostAX.sendShortcut(keyCode: 46, flags: [.maskCommand], to: app.processIdentifier)
        return .shortcutSent
    }

    @discardableResult
    public func closeFrontmostWindow() -> FrontmostWindowActionResult {
        guard let app = FrontmostAX.frontmostApp() else { return .ignored }
        if let window = FrontmostAX.frontmostWindow(of: app),
           let closeButton = FrontmostAX.elementAttribute(kAXCloseButtonAttribute as CFString, of: window) {
            let error = AXUIElementPerformAction(closeButton, kAXPressAction as CFString)
            if error == .success {
                return .axSucceeded
            }
        }
        // ⌘W
        FrontmostAX.sendShortcut(keyCode: 13, flags: [.maskCommand], to: app.processIdentifier)
        return .shortcutSent
    }
}

/// 最前台应用与窗口的公共辅助功能查询/操作。
enum FrontmostAX {
    static func frontmostApp() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return nil }
        return app
    }

    /// 最前台应用的焦点窗口，依次尝试 AXFocusedWindow、AXMainWindow、AXWindows 第一个。
    static func frontmostWindow(of app: NSRunningApplication) -> AXUIElement? {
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

    static func copyAttribute(_ attribute: CFString, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute, &value)
        return error == .success ? value : nil
    }

    static func elementAttribute(_ attribute: CFString, of element: AXUIElement) -> AXUIElement? {
        guard let value = copyAttribute(attribute, of: element),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func boolAttribute(_ attribute: CFString, of element: AXUIElement) -> Bool? {
        guard let value = copyAttribute(attribute, of: element),
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue((value as! CFBoolean))
    }

    static func setBoolAttribute(_ newValue: Bool, attribute: CFString, of element: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        let settableError = AXUIElementIsAttributeSettable(element, attribute, &settable)
        guard settableError == .success, settable.boolValue else { return false }
        let value: CFBoolean = newValue ? kCFBooleanTrue! : kCFBooleanFalse!
        return AXUIElementSetAttributeValue(element, attribute, value) == .success
    }

    static func sendShortcut(keyCode: CGKeyCode, flags: CGEventFlags, to pid: pid_t) {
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
