import AppKit

/// 四个窗口手势动作：张开进入全屏、捏合退出全屏、向下滑最小化、向上滑关闭。
public enum WindowGestureAction: Equatable, Sendable {
    case enterFullScreen
    case exitFullScreen
    case minimizeWindow
    case closeWindow
}

/// 手势动作的执行目标（最前台应用窗口，或宿主应用自己的窗口）。
@MainActor
public protocol WindowGestureTarget: AnyObject {
    func perform(_ action: WindowGestureAction)
}

/// 默认目标：操作最前台应用窗口（通过辅助功能，失败兜底快捷键）。
@MainActor
public final class FrontmostAppWindowTarget: WindowGestureTarget {
    private let fullScreenController = FrontmostFullScreenController()
    private let windowController = FrontmostWindowController()

    public init() {}

    public func perform(_ action: WindowGestureAction) {
        switch action {
        case .enterFullScreen:
            fullScreenController.setFrontmostWindowFullScreen(true)
        case .exitFullScreen:
            fullScreenController.setFrontmostWindowFullScreen(false)
        case .minimizeWindow:
            windowController.minimizeFrontmostWindow()
        case .closeWindow:
            windowController.closeFrontmostWindow()
        }
    }
}

/// 本地窗口目标：直接操作宿主应用自己的 `NSWindow`，不需要辅助功能或全局监听权限。
@MainActor
public final class LocalWindowTarget: WindowGestureTarget {
    private let windowProvider: @MainActor () -> NSWindow?

    public init(windowProvider: @escaping @MainActor () -> NSWindow?) {
        self.windowProvider = windowProvider
    }

    public convenience init(window: NSWindow) {
        self.init { [weak window] in window }
    }

    public func perform(_ action: WindowGestureAction) {
        guard let window = windowProvider() else { return }
        switch action {
        case .enterFullScreen:
            if !window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
        case .exitFullScreen:
            if window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
        case .minimizeWindow:
            window.miniaturize(nil)
        case .closeWindow:
            window.performClose(nil)
        }
    }
}

/// 无修饰键的窗口手势识别与执行引擎。
/// 只负责识别四个手势并调用目标执行动作，不检查 Control 等修饰键；修饰键与全局监听由宿主应用决定。
@MainActor
public final class WindowGestureEngine {
    /// 宿主自定义动作。返回 true 表示宿主已完整处理，跳过默认 `target`；
    /// 返回 false 表示宿主只做前置处理（或未处理），继续执行默认动作。
    public var onAction: ((WindowGestureAction) -> Bool)?
    /// 某动作是否启用；未设置时默认全部启用。可用于菜单开关。
    public var isActionEnabled: ((WindowGestureAction) -> Bool)?

    /// 需要同时按住的修饰键；默认空集合表示不需要任何按键。
    public var requiredModifiers: NSEvent.ModifierFlags
    public var fullScreenThreshold: CGFloat
    public var swipeThreshold: CGFloat
    public var debounceInterval: TimeInterval

    private enum Modality {
        case magnify
        case scroll
        case swipe
    }

    private var target: WindowGestureTarget

    // 捏合/张开手势状态
    private var magnifyAccumulator: MagnifyGestureAccumulator
    private var magnifyResetWorkItem: DispatchWorkItem?
    private var lastMagnifyTriggerTime: TimeInterval = 0

    // 双指滑动手势状态
    private var scrollAction: WindowGestureAction?
    private var scrollPending = false
    private var scrollAccumulated: CGFloat = 0
    private var scrollTriggered = false
    private var scrollResetWorkItem: DispatchWorkItem?
    private var lastScrollTriggerTime: TimeInterval = 0
    private var lastSwipeTriggerTime: TimeInterval = 0

    public init(
        target: WindowGestureTarget? = nil,
        requiredModifiers: NSEvent.ModifierFlags = [],
        fullScreenThreshold: CGFloat = 0.20,
        swipeThreshold: CGFloat = 120,
        debounceInterval: TimeInterval = 0.6
    ) {
        self.target = target ?? FrontmostAppWindowTarget()
        self.requiredModifiers = requiredModifiers
        self.fullScreenThreshold = fullScreenThreshold
        self.swipeThreshold = swipeThreshold
        self.debounceInterval = debounceInterval
        self.magnifyAccumulator = MagnifyGestureAccumulator(threshold: fullScreenThreshold)
    }

    /// 处理 magnify 事件；返回 true 表示消费（吞掉）该事件。
    @discardableResult
    public func handleMagnify(_ event: TrackpadMagnifyEvent) -> Bool {
        guard matchesModifiers(event.modifierFlags),
              isEnabled(.enterFullScreen) || isEnabled(.exitFullScreen) else {
            resetMagnify()
            return false
        }
        let phase = event.phase
        if phase == .began {
            cancelMagnifyReset()
        }
        if phase == .ended || phase == .cancelled {
            resetMagnify()
            return true
        }
        magnifyAccumulator.threshold = fullScreenThreshold
        if let trigger = magnifyAccumulator.accumulate(magnification: event.magnification, phase: phase) {
            let action: WindowGestureAction = trigger == .zoomIn
                ? .enterFullScreen
                : .exitFullScreen
            schedule(action, modality: .magnify)
        }
        if phase.isEmpty {
            cancelMagnifyReset()
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor in self?.resetMagnify() }
            }
            magnifyResetWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
        }
        return true
    }

    /// 处理触控板双指滚动事件；返回 true 表示消费（吞掉）该事件。
    @discardableResult
    public func handleScroll(_ event: TrackpadScrollEvent) -> Bool {
        guard matchesModifiers(event.modifierFlags),
              event.hasPreciseScrollingDeltas,
              isEnabled(.minimizeWindow) || isEnabled(.closeWindow) else {
            resetScroll()
            return false
        }
        // 惯性滚动阶段也吞掉，避免窗口操作后前台应用继续滚动
        if !event.momentumPhase.isEmpty {
            return true
        }
        let phase = event.phase
        if phase == .ended || phase == .cancelled {
            let wasActive = scrollPending || scrollAction != nil
            resetScroll()
            return wasActive
        }
        if phase == .began || (!scrollPending && scrollAction == nil) {
            cancelScrollReset()
            scrollAccumulated = 0
            scrollTriggered = false
            scrollAction = nil
            scrollPending = true
        }
        if scrollAction == nil {
            guard abs(event.deltaY) > 0.01 else {
                return scrollPending
            }
            // 物理方向：手指向下（deltaY < 0）最小化，向上（deltaY > 0）关闭
            let candidate: WindowGestureAction = event.deltaY < 0 ? .minimizeWindow : .closeWindow
            guard isEnabled(candidate) else {
                resetScroll()
                return false
            }
            scrollAction = candidate
            scrollAccumulated = 0
            scrollTriggered = false
        }
        guard let action = scrollAction else { return scrollPending }
        let deltaForAction = action == .minimizeWindow ? -event.deltaY : event.deltaY
        if deltaForAction > 0 && !scrollTriggered {
            scrollAccumulated += deltaForAction
            if scrollAccumulated >= swipeThreshold {
                scrollTriggered = true
                schedule(action, modality: .scroll)
            }
        }
        if phase.isEmpty {
            cancelScrollReset()
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor in self?.resetScroll() }
            }
            scrollResetWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
        }
        return true
    }

    /// 处理一次已识别的三指上下滑（如来自 `TrackpadTouchView` 原始触摸）：
    /// 下滑默认最小化窗口，上滑默认关闭窗口；宿主可通过 `onAction` 覆盖。
    /// 若配置了 `requiredModifiers`，宿主需通过 `modifierFlags` 传入当前修饰键。
    @discardableResult
    public func handleThreeFingerSwipe(
        _ direction: TrackpadThreeFingerSwipeDirection,
        modifierFlags: NSEvent.ModifierFlags = []
    ) -> Bool {
        guard matchesModifiers(modifierFlags) else {
            reset()
            return false
        }
        let action: WindowGestureAction = direction == .down ? .minimizeWindow : .closeWindow
        guard isEnabled(action) else { return false }
        schedule(action, modality: .swipe)
        return true
    }

    /// 更换动作执行目标（可在窗口创建后再设置）。
    public func setTarget(_ target: WindowGestureTarget) {
        self.target = target
    }

    public func reset() {
        resetMagnify()
        resetScroll()
    }

    private func isEnabled(_ action: WindowGestureAction) -> Bool {
        isActionEnabled?(action) ?? true
    }

    private func matchesModifiers(_ modifiers: NSEvent.ModifierFlags) -> Bool {
        requiredModifiers.isEmpty || modifiers.contains(requiredModifiers)
    }

    private func schedule(_ action: WindowGestureAction, modality: Modality) {
        guard isEnabled(action) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        switch modality {
        case .magnify:
            guard now - lastMagnifyTriggerTime >= debounceInterval else { return }
            lastMagnifyTriggerTime = now
        case .scroll:
            guard now - lastScrollTriggerTime >= debounceInterval else { return }
            lastScrollTriggerTime = now
        case .swipe:
            guard now - lastSwipeTriggerTime >= debounceInterval else { return }
            lastSwipeTriggerTime = now
        }
        // 异步执行动作，避免阻塞全局事件 tap 回调
        Task { @MainActor [weak self] in
            guard let self else { return }
            let handledByHost = self.onAction?(action) ?? false
            if !handledByHost {
                self.target.perform(action)
            }
        }
    }

    private func resetMagnify() {
        cancelMagnifyReset()
        magnifyAccumulator.reset()
    }

    private func cancelMagnifyReset() {
        magnifyResetWorkItem?.cancel()
        magnifyResetWorkItem = nil
    }

    private func resetScroll() {
        cancelScrollReset()
        scrollPending = false
        scrollAccumulated = 0
        scrollTriggered = false
        scrollAction = nil
    }

    private func cancelScrollReset() {
        scrollResetWorkItem?.cancel()
        scrollResetWorkItem = nil
    }
}
