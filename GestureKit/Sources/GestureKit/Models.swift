import AppKit


/// 三指纵向滑动方向。
public enum TrackpadThreeFingerSwipeDirection: Sendable {
    case up
    case down
}

/// 一次触控板三指滑动手势事件。
public struct TrackpadSwipeEvent {
    public let window: NSWindow?
    public let direction: TrackpadThreeFingerSwipeDirection
    public let deltaX: CGFloat
    public let deltaY: CGFloat
    public let phase: NSEvent.Phase
    public let modifierFlags: NSEvent.ModifierFlags

    public init(
        window: NSWindow?,
        direction: TrackpadThreeFingerSwipeDirection,
        deltaX: CGFloat,
        deltaY: CGFloat,
        phase: NSEvent.Phase,
        modifierFlags: NSEvent.ModifierFlags = []
    ) {
        self.window = window
        self.direction = direction
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.phase = phase
        self.modifierFlags = modifierFlags
    }
}

/// 一次触控板/鼠标滚动事件，方向已按物理手指移动补偿自然滚动。
public struct TrackpadScrollEvent {
    public let window: NSWindow?
    public let locationInWindow: CGPoint
    /// 物理方向偏移：正值表示手指向右/向上。
    public let deltaX: CGFloat
    public let deltaY: CGFloat
    public let phase: NSEvent.Phase
    public let momentumPhase: NSEvent.Phase
    public let hasPreciseScrollingDeltas: Bool
    public let isDirectionInvertedFromDevice: Bool
    /// 事件携带的修饰键状态（如按住 Control 时才触发全局手势）。
    public let modifierFlags: NSEvent.ModifierFlags

    public init(
        window: NSWindow?,
        locationInWindow: CGPoint,
        deltaX: CGFloat,
        deltaY: CGFloat,
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase,
        hasPreciseScrollingDeltas: Bool,
        isDirectionInvertedFromDevice: Bool,
        modifierFlags: NSEvent.ModifierFlags = []
    ) {
        self.window = window
        self.locationInWindow = locationInWindow
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.phase = phase
        self.momentumPhase = momentumPhase
        self.hasPreciseScrollingDeltas = hasPreciseScrollingDeltas
        self.isDirectionInvertedFromDevice = isDirectionInvertedFromDevice
        self.modifierFlags = modifierFlags
    }
}

/// 一次触控板捏合/张开（magnify）事件。
public struct TrackpadMagnifyEvent {
    public let window: NSWindow?
    public let locationInWindow: CGPoint
    public let magnification: CGFloat
    public let phase: NSEvent.Phase
    /// 事件携带的修饰键状态（如按住 Control 时才触发全局手势）。
    public let modifierFlags: NSEvent.ModifierFlags

    public init(
        window: NSWindow?,
        locationInWindow: CGPoint,
        magnification: CGFloat,
        phase: NSEvent.Phase,
        modifierFlags: NSEvent.ModifierFlags = []
    ) {
        self.window = window
        self.locationInWindow = locationInWindow
        self.magnification = magnification
        self.phase = phase
        self.modifierFlags = modifierFlags
    }
}

/// 窗口全屏的通用辅助。
public enum WindowFullScreen {
    @MainActor
    public static func isFullScreen(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.fullScreen)
    }

    @MainActor
    public static func toggle(_ window: NSWindow) {
        window.toggleFullScreen(nil)
    }

    @MainActor
    public static func set(_ window: NSWindow, fullScreen: Bool) {
        if isFullScreen(window) != fullScreen {
            window.toggleFullScreen(nil)
        }
    }
}
