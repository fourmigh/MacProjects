import AppKit

/// 全局触控板捏合/张开监听器：监听发往其他应用（最前台应用）的 magnify 事件。
/// 需要「输入监控」权限；全局监听只能观察事件，无法消费事件。
@MainActor
public final class GlobalTrackpadMonitor {
    /// 收到全局 magnify 事件时回调（`window` 为 nil）。
    public var onMagnify: ((TrackpadMagnifyEvent) -> Void)?

    private var globalMonitor: Any?

    public var isInstalled: Bool { globalMonitor != nil }

    public init() {}

    deinit {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
    }

    /// 安装全局监听。返回是否成功安装（无权限时可能返回 false 或不产生事件）。
    @discardableResult
    public func install() -> Bool {
        guard globalMonitor == nil else { return true }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.magnify]) { [weak self] event in
            let magnify = TrackpadMagnifyEvent(
                window: event.window,
                locationInWindow: event.locationInWindow,
                magnification: event.magnification,
                phase: event.phase,
                modifierFlags: event.modifierFlags
            )
            Task { @MainActor in
                self?.onMagnify?(magnify)
            }
        }
        return globalMonitor != nil
    }

    public func uninstall() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
    }

    /// 重新安装全局监听（例如刚刚授予输入监控权限后）。
    @discardableResult
    public func reinstall() -> Bool {
        uninstall()
        return install()
    }
}
