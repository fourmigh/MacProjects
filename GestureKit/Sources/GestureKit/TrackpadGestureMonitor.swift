import AppKit

/// 应用内触控板手势监听器：统一处理滚动、捏合、鼠标活动与双击事件。
/// 使用 `NSEvent` 局部监听；全局双击仅在应用前台时回调。
@MainActor
public final class TrackpadGestureMonitor {
    /// 返回 true 表示消费该滚动事件。
    public var onScroll: ((TrackpadScrollEvent) -> Bool)?
    /// 返回 true 表示消费该 magnify 事件。
    public var onMagnify: ((TrackpadMagnifyEvent) -> Bool)?
    /// 三指上/下滑时回调；返回 true 表示消费该 swipe 事件。
    public var onThreeFingerSwipe: ((TrackpadSwipeEvent) -> Bool)?
    public var onDoubleClick: (() -> Void)?
    public var onGlobalDoubleClick: (() -> Void)?
    /// 鼠标移动、拖动、右键或单击（非双击）时回调，用于呼出控件/重置隐藏计时。
    public var onActivity: (() -> Void)?

    private var localMonitor: Any?
    private var globalMonitor: Any?

    public init() {}

    deinit {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
    }

    public func install() {
        guard localMonitor == nil else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel, .magnify, .swipe, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .mouseMoved]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            let clicks = event.clickCount
            guard clicks >= 2 else { return }
            Task { @MainActor in
                guard NSApp.isActive else { return }
                self?.onGlobalDoubleClick?()
            }
        }
    }

    public func uninstall() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
    }

    public func enableMouseMovedEvents(for window: NSWindow?) {
        window?.acceptsMouseMovedEvents = true
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDown:
            onActivity?()
            return event
        case .leftMouseDown:
            onActivity?()
            if event.clickCount >= 2 {
                onDoubleClick?()
                return nil
            }
            return event
        case .scrollWheel:
            let inverted = event.isDirectionInvertedFromDevice
            let dx = inverted ? -event.scrollingDeltaX : event.scrollingDeltaX
            let dy = inverted ? -event.scrollingDeltaY : event.scrollingDeltaY
            let scroll = TrackpadScrollEvent(
                window: event.window,
                locationInWindow: event.locationInWindow,
                deltaX: dx,
                deltaY: dy,
                phase: event.phase,
                momentumPhase: event.momentumPhase,
                hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas,
                isDirectionInvertedFromDevice: inverted,
                modifierFlags: event.modifierFlags
            )
            if onScroll?(scroll) == true { return nil }
            return event
        case .magnify:
            let magnify = TrackpadMagnifyEvent(
                window: event.window,
                locationInWindow: event.locationInWindow,
                magnification: event.magnification,
                phase: event.phase,
                modifierFlags: event.modifierFlags
            )
            if onMagnify?(magnify) == true { return nil }
            return event
        case .swipe:
            // AppKit 的三指滑动事件：只处理纵向滑动，deltaY > 0 表示向上滑。
            guard event.deltaY != 0, abs(event.deltaY) > abs(event.deltaX) else { return event }
            let direction: TrackpadThreeFingerSwipeDirection = event.deltaY < 0 ? .down : .up
            let swipe = TrackpadSwipeEvent(
                window: event.window,
                direction: direction,
                deltaX: event.deltaX,
                deltaY: event.deltaY,
                phase: event.phase,
                modifierFlags: event.modifierFlags
            )
            if onThreeFingerSwipe?(swipe) == true { return nil }
            return event
        default:
            return event
        }
    }
}
