import CoreGraphics

/// 三指上下滑识别器：只关心触控板归一化坐标的纵向位移。
/// 可同时用于 `TrackpadTouchView` 原始触摸和全局/窗口级 `.gesture` 事件监听。
public final class ThreeFingerSwipeRecognizer {
    /// 三指平均纵坐标位移阈值（归一化坐标，默认 0.18）。
    public var threshold: CGFloat
    /// 识别到三指上/下滑时回调；一次三指手势只触发一次。
    public var onSwipe: ((TrackpadThreeFingerSwipeDirection) -> Void)?

    private var active = false
    private var startY: CGFloat = 0
    private var triggered = false

    public init(threshold: CGFloat = 0.18, onSwipe: ((TrackpadThreeFingerSwipeDirection) -> Void)? = nil) {
        self.threshold = threshold
        self.onSwipe = onSwipe
    }

    /// 输入当前所有 touching 手指的归一化坐标。
    public func update(positions: [CGPoint]) {
        if positions.count == 3 {
            let avgY = positions.map { $0.y }.reduce(0, +) / 3
            if !active {
                active = true
                startY = avgY
                triggered = false
                return
            }
            guard !triggered else { return }
            let delta = avgY - startY
            if abs(delta) >= threshold {
                triggered = true
                onSwipe?(delta > 0 ? .up : .down)
            }
        } else {
            // 少于 3 指（抬起）或超过 3 指时结束本次三指手势
            reset()
        }
    }

    public func reset() {
        active = false
        startY = 0
        triggered = false
    }
}
