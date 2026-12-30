import AppKit

/// 全局窗口手势控制器：组合 `GlobalTrackpadMonitor` 与 `WindowGestureEngine`。
/// 识别四个窗口手势（默认不需要任何修饰键），宿主可传入 `requiredModifiers`（例如 `.control`）要求按键组合。
@MainActor
public final class GlobalWindowGestureController {
    private let monitor = GlobalTrackpadMonitor()
    public let engine: WindowGestureEngine

    public init(
        requiredModifiers: NSEvent.ModifierFlags = [],
        target: WindowGestureTarget? = nil,
        fullScreenThreshold: CGFloat = 0.20,
        swipeThreshold: CGFloat = 120,
        debounceInterval: TimeInterval = 0.6
    ) {
        self.engine = WindowGestureEngine(
            target: target,
            requiredModifiers: requiredModifiers,
            fullScreenThreshold: fullScreenThreshold,
            swipeThreshold: swipeThreshold,
            debounceInterval: debounceInterval
        )
        monitor.onMagnify = { [weak self] event in
            self?.engine.handleMagnify(event) ?? false
        }
        monitor.onScroll = { [weak self] event in
            self?.engine.handleScroll(event) ?? false
        }
    }

    /// 某动作是否启用（可用于菜单开关）。
    public var isActionEnabled: ((WindowGestureAction) -> Bool)? {
        get { engine.isActionEnabled }
        set { engine.isActionEnabled = newValue }
    }

    /// 宿主自定义动作；返回 true 表示跳过默认目标，false 表示继续执行默认动作。
    public var onAction: ((WindowGestureAction) -> Bool)? {
        get { engine.onAction }
        set { engine.onAction = newValue }
    }

    public var isInstalled: Bool { monitor.isInstalled }

    /// 安装全局事件监听；没有权限时返回 false，授权后可再次调用。
    @discardableResult
    public func start() -> Bool {
        monitor.install()
    }

    public func stop() {
        monitor.uninstall()
    }

    @discardableResult
    public func reinstall() -> Bool {
        monitor.reinstall()
    }

    public func reset() {
        engine.reset()
    }
}
