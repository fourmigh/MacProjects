import AppKit
import CoreGraphics

@MainActor
public protocol TouchpadMouseInjecting: AnyObject {
    /// 光标相对移动；dx/dy 是相对触摸区域归一化尺寸的增量，向右/向下为正。
    func move(dx: Float, dy: Float)
    func leftClick()
    func rightClick()
    /// 滚动增量；deltaX/deltaY 是相对触摸区域归一化尺寸的增量，向右/向下为正。
    func scroll(deltaX: Float, deltaY: Float)
}

/// 用 `CGEvent` 注入系统鼠标事件，控制整个 macOS 的光标与点击（不限于 WebFilm 窗口）。
/// 需要辅助功能权限；没有权限时系统会忽略注入事件。
@MainActor
public final class CGEventMouseInjector: TouchpadMouseInjecting {
    /// 光标移动倍率：1.0 表示手机触摸区域铺满时对应整个主屏幕。
    public var movementScale: CGFloat
    /// 滚轮倍率：1.0 表示手机触摸区域铺满时对应整个主屏幕的滚动像素。
    public var scrollScale: CGFloat
    public var screenSizeProvider: () -> CGSize

    public init(
        movementScale: CGFloat = 1.0,
        scrollScale: CGFloat = 1.5,
        screenSizeProvider: (() -> CGSize)? = nil
    ) {
        self.movementScale = movementScale
        self.scrollScale = scrollScale
        self.screenSizeProvider = screenSizeProvider ?? {
            CGDisplayBounds(CGMainDisplayID()).size
        }
    }

    public func move(dx: Float, dy: Float) {
        let current = CGEvent(source: nil)?.location ?? .zero
        let target = Self.movedPoint(
            from: current,
            dx: dx,
            dy: dy,
            screenSize: screenSizeProvider(),
            scale: movementScale
        )
        guard target != current else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        let event = CGEvent(
            mouseEventSource: source,
            mouseType: .mouseMoved,
            mouseCursorPosition: target,
            mouseButton: .left
        )
        event?.post(tap: .cghidEventTap)
    }

    public func leftClick() {
        click(down: .leftMouseDown, up: .leftMouseUp, button: .left)
    }

    public func rightClick() {
        click(down: .rightMouseDown, up: .rightMouseUp, button: .right)
    }

    public func scroll(deltaX: Float, deltaY: Float) {
        let (vertical, horizontal) = Self.scrollDeltas(
            dx: deltaX,
            dy: deltaY,
            screenSize: screenSizeProvider(),
            scale: scrollScale
        )
        guard vertical != 0 || horizontal != 0 else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: .pixel,
            wheelCount: 2,
            wheel1: vertical,
            wheel2: horizontal,
            wheel3: 0
        )
        event?.post(tap: .cghidEventTap)
    }

    /// 纯函数：把归一化位移换算成目标光标位置。`CGEvent.location` 使用主屏左上角为原点的坐标，
    /// y 向下为正，与手机触摸坐标方向一致。
    public static func movedPoint(
        from current: CGPoint,
        dx: Float,
        dy: Float,
        screenSize: CGSize,
        scale: CGFloat = 1
    ) -> CGPoint {
        let x = current.x + CGFloat(dx) * screenSize.width * scale
        let y = current.y + CGFloat(dy) * screenSize.height * scale
        return CGPoint(x: x, y: y)
    }

    /// 纯函数：把归一化滚动增量换算成像素滚动值。
    /// 方向与触控板自然滚动一致：手指向下（dy > 0）对应内容向下（滚动到上方内容），
    /// 手指向右（dx > 0）对应内容向右。
    public static func scrollDeltas(
        dx: Float,
        dy: Float,
        screenSize: CGSize,
        scale: CGFloat = 1.5
    ) -> (vertical: Int32, horizontal: Int32) {
        let vertical = Int32((CGFloat(dy) * screenSize.height * scale).rounded())
        let horizontal = Int32((CGFloat(dx) * screenSize.width * scale).rounded())
        return (vertical, horizontal)
    }

    private func click(down: CGEventType, up: CGEventType, button: CGMouseButton) {
        let source = CGEventSource(stateID: .hidSystemState)
        let location = CGEvent(source: nil)?.location ?? .zero
        let downEvent = CGEvent(
            mouseEventSource: source,
            mouseType: down,
            mouseCursorPosition: location,
            mouseButton: button
        )
        let upEvent = CGEvent(
            mouseEventSource: source,
            mouseType: up,
            mouseCursorPosition: location,
            mouseButton: button
        )
        downEvent?.setIntegerValueField(.mouseEventClickState, value: 1)
        upEvent?.setIntegerValueField(.mouseEventClickState, value: 1)
        downEvent?.post(tap: .cghidEventTap)
        upEvent?.post(tap: .cghidEventTap)
    }
}
