import AppKit
import CoreGraphics

/// 全局触控板手势监听器：通过 CGEventTap 监听系统 magnify 手势与滚动（双指滑动）事件。
/// 需要「辅助功能」权限；支持按需消费（吞掉）事件，避免前台应用同时缩放或滚动。
///
/// 注意：`NSEvent.addGlobalMonitorForEvents(matching: [.magnify])` 不会收到触控板手势事件，
/// 因此这里直接监听 `CGEvent` 的 gesture 事件（type 29，subtype 8 = zoom）与 scrollWheel 事件。
@MainActor
public final class GlobalTrackpadMonitor {
    /// 收到全局 magnify 事件时回调（`window` 为 nil）；返回 true 表示消费（吞掉）该事件。
    public var onMagnify: ((TrackpadMagnifyEvent) -> Bool)?
    /// 收到全局触控板滚动（双指滑动）事件时回调（`window` 为 nil）；返回 true 表示消费（吞掉）该事件。
    public var onScroll: ((TrackpadScrollEvent) -> Bool)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    public var isInstalled: Bool { eventTap != nil }

    public init() {}

    deinit {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
    }

    /// 安装全局事件 tap。没有权限或创建失败时返回 false。
    @discardableResult
    public func install() -> Bool {
        guard eventTap == nil else { return true }
        let mask: CGEventMask =
            (1 << CGEventMask(GlobalGestureEvent.gestureType)) |
            (1 << CGEventMask(GlobalGestureEvent.magnifyType)) |
            (1 << CGEventMask(CGEventType.scrollWheel.rawValue))
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            // 使用 defaultTap 以便按需消费事件；listenOnly 在部分系统版本上收不到手势事件。
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: GlobalTrackpadMonitor.eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        return true
    }

    public func uninstall() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
    }

    /// 重新安装全局事件 tap（例如刚刚授予权限后）。
    @discardableResult
    public func reinstall() -> Bool {
        uninstall()
        return install()
    }

    /// 在主线程同步处理事件并返回是否消费，保证事件 tap 能立即决定拦截或放行。
    private func handle(_ payload: GlobalGestureEvent.Payload) -> Bool {
        let event = TrackpadMagnifyEvent(
            window: nil,
            locationInWindow: .zero,
            magnification: payload.magnification,
            phase: payload.phase,
            modifierFlags: payload.modifierFlags
        )
        return onMagnify?(event) ?? false
    }

    private func handleScroll(_ event: TrackpadScrollEvent) -> Bool {
        onScroll?(event) ?? false
    }

    private func reenableTap() {
        guard let eventTap else { return }
        CGEvent.tapEnable(tap: eventTap, enable: true)
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let monitor = Unmanaged<GlobalTrackpadMonitor>.fromOpaque(userInfo).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            Task { @MainActor in monitor.reenableTap() }
            return Unmanaged.passUnretained(event)
        }
        if type.rawValue == CGEventType.scrollWheel.rawValue {
            guard let scroll = GlobalGestureEvent.scrollEvent(from: event) else {
                return Unmanaged.passUnretained(event)
            }
            let consumed: Bool
            if Thread.isMainThread {
                consumed = MainActor.assumeIsolated { monitor.handleScroll(scroll) }
            } else {
                consumed = DispatchQueue.main.sync {
                    MainActor.assumeIsolated { monitor.handleScroll(scroll) }
                }
            }
            return consumed ? nil : Unmanaged.passUnretained(event)
        }
        guard let payload = GlobalGestureEvent.payload(from: type.rawValue, event: event) else {
            return Unmanaged.passUnretained(event)
        }
        let consumed: Bool
        if Thread.isMainThread {
            consumed = MainActor.assumeIsolated { monitor.handle(payload) }
        } else {
            consumed = DispatchQueue.main.sync {
                MainActor.assumeIsolated { monitor.handle(payload) }
            }
        }
        return consumed ? nil : Unmanaged.passUnretained(event)
    }
}

/// 私有/半公开的 CGEvent 手势字段读取。
private enum GlobalGestureEvent {
    struct Payload {
        let magnification: CGFloat
        let phase: NSEvent.Phase
        let modifierFlags: NSEvent.ModifierFlags
    }

    static let gestureType: UInt32 = 29 // NSEventTypeGesture
    static let magnifyType: UInt32 = 30 // NSEventTypeMagnify
    static let gestureSubtypeField = CGEventField(rawValue: 110)!
    static let magnificationField = CGEventField(rawValue: 113)!
    static let gesturePhaseField = CGEventField(rawValue: 132)!
    static let magnifySubtype: Int64 = 8 // kIOHIDEventTypeZoom

    static func payload(from type: UInt32, event: CGEvent) -> Payload? {
        if type == gestureType {
            guard event.getIntegerValueField(gestureSubtypeField) == magnifySubtype else { return nil }
            let magnification = CGFloat(event.getDoubleValueField(magnificationField))
            let rawPhase = event.getIntegerValueField(gesturePhaseField)
            return Payload(
                magnification: magnification,
                phase: phase(from: rawPhase),
                modifierFlags: modifiers(from: event.flags)
            )
        }
        if type == magnifyType, let nsEvent = NSEvent(cgEvent: event) {
            return Payload(
                magnification: nsEvent.magnification,
                phase: nsEvent.phase,
                modifierFlags: nsEvent.modifierFlags
            )
        }
        return nil
    }

    static func scrollEvent(from event: CGEvent) -> TrackpadScrollEvent? {
        guard let nsEvent = NSEvent(cgEvent: event) else { return nil }
        let inverted = nsEvent.isDirectionInvertedFromDevice
        let dx = inverted ? -nsEvent.scrollingDeltaX : nsEvent.scrollingDeltaX
        let dy = inverted ? -nsEvent.scrollingDeltaY : nsEvent.scrollingDeltaY
        return TrackpadScrollEvent(
            window: nil,
            locationInWindow: .zero,
            deltaX: dx,
            deltaY: dy,
            phase: nsEvent.phase,
            momentumPhase: nsEvent.momentumPhase,
            hasPreciseScrollingDeltas: nsEvent.hasPreciseScrollingDeltas,
            isDirectionInvertedFromDevice: inverted,
            modifierFlags: nsEvent.modifierFlags
        )
    }

    private static func phase(from raw: Int64) -> NSEvent.Phase {
        if raw & Int64(CGGesturePhase.cancelled.rawValue) != 0 { return .cancelled }
        if raw & Int64(CGGesturePhase.ended.rawValue) != 0 { return .ended }
        if raw & Int64(CGGesturePhase.began.rawValue) != 0 { return .began }
        if raw & Int64(CGGesturePhase.changed.rawValue) != 0 { return .changed }
        return []
    }

    private static func modifiers(from flags: CGEventFlags) -> NSEvent.ModifierFlags {
        var result: NSEvent.ModifierFlags = []
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskCommand) { result.insert(.command) }
        return result
    }
}
