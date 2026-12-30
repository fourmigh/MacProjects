import AppKit

/// 捏合/张开手势的累计识别状态（阈值默认 0.20），供 `WindowGestureEngine` 与 `PinchFullScreenGesture` 复用。
struct MagnifyGestureAccumulator {
    enum Trigger {
        case zoomIn
        case zoomOut
    }

    var threshold: CGFloat
    private var accumulated: CGFloat = 0
    private var triggered = false

    init(threshold: CGFloat) {
        self.threshold = threshold
    }

    /// 处理一次 magnify 事件（包含 began/ended/cancelled 阶段），达到阈值时只返回一次触发方向。
    mutating func accumulate(magnification: CGFloat, phase: NSEvent.Phase) -> Trigger? {
        if phase == .began {
            reset()
        }
        if phase == .ended || phase == .cancelled {
            reset()
            return nil
        }
        guard !triggered else { return nil }
        accumulated += magnification
        guard abs(accumulated) >= threshold else { return nil }
        triggered = true
        return accumulated > 0 ? .zoomIn : .zoomOut
    }

    mutating func reset() {
        accumulated = 0
        triggered = false
    }
}
