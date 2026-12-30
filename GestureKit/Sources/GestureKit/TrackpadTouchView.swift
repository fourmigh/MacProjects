import AppKit

/// 透明触摸跟踪视图：读取手指在触控板上的物理位置（归一化 x），并识别单指双击与三指上下滑。
public final class TrackpadTouchView: NSView {
    /// 当前手指平均归一化 x（0 最左，1 最右），手指全部抬起时回调 nil。
    public var onTouchX: ((CGFloat?) -> Void)?
    /// 单指快速轻点两次时回调（不依赖系统「轻点来点按」）。
    public var onDoubleTap: (() -> Void)?
    /// 三指上下滑时回调；一次三指手势只触发一次。
    public var onThreeFingerSwipe: ((TrackpadThreeFingerSwipeDirection) -> Void)?
    /// 三指平均纵坐标位移阈值（归一化坐标，默认 0.18）。
    public var threeFingerSwipeThreshold: CGFloat = 0.18

    private var tapStartTime: TimeInterval?
    private var tapStartCenter: NSPoint?
    private var tapMaxMovement: CGFloat = 0
    private var tapMaxCount = 0
    private var lastTapEndTime: TimeInterval?
    private var threeActive = false
    private var threeStartY: CGFloat = 0
    private var threeTriggered = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureTouchAcceptance()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureTouchAcceptance()
    }

    private func configureTouchAcceptance() {
        if responds(to: NSSelectorFromString("setAcceptsTouchEvents:")) {
            setValue(true, forKey: "acceptsTouchEvents")
        }
        if responds(to: NSSelectorFromString("setWantsRestingTouches:")) {
            setValue(false, forKey: "wantsRestingTouches")
        }
    }

    public override func touchesBegan(with event: NSEvent) {
        updateTouches(event)
    }

    public override func touchesMoved(with event: NSEvent) {
        updateTouches(event)
    }

    public override func touchesEnded(with event: NSEvent) {
        updateTouches(event)
    }

    public override func touchesCancelled(with event: NSEvent) {
        updateTouches(event)
    }

    private func updateTouches(_ event: NSEvent) {
        let touching = event.touches(matching: .touching, in: self)
        let positions = touching.map { $0.normalizedPosition }
        let xs = positions.map { $0.x }
        onTouchX?(xs.isEmpty ? nil : xs.reduce(0, +) / CGFloat(xs.count))

        updateThreeFingerSwipe(positions: positions)

        let now = event.timestamp > 0 ? event.timestamp : ProcessInfo.processInfo.systemUptime
        if positions.isEmpty {
            guard let start = tapStartTime else { return }
            let duration = now - start
            let validTap = duration >= 0 && duration <= 0.30 &&
                tapMaxMovement <= 0.06 && tapMaxCount == 1
            tapStartTime = nil
            tapStartCenter = nil
            if validTap {
                if let last = lastTapEndTime, now - last <= 0.40 {
                    lastTapEndTime = nil
                    onDoubleTap?()
                } else {
                    lastTapEndTime = now
                }
            } else {
                lastTapEndTime = nil
            }
            return
        }

        let center = NSPoint(
            x: positions.map { $0.x }.reduce(0, +) / CGFloat(positions.count),
            y: positions.map { $0.y }.reduce(0, +) / CGFloat(positions.count)
        )
        if let startCenter = tapStartCenter, tapStartTime != nil {
            let dx = center.x - startCenter.x
            let dy = center.y - startCenter.y
            tapMaxMovement = max(tapMaxMovement, sqrt(dx * dx + dy * dy))
            tapMaxCount = max(tapMaxCount, positions.count)
        } else {
            tapStartTime = now
            tapStartCenter = center
            tapMaxMovement = 0
            tapMaxCount = positions.count
        }
    }

    private func updateThreeFingerSwipe(positions: [NSPoint]) {
        if positions.count == 3 {
            let avgY = positions.map { $0.y }.reduce(0, +) / CGFloat(positions.count)
            if !threeActive {
                threeActive = true
                threeStartY = avgY
                threeTriggered = false
                return
            }
            guard !threeTriggered else { return }
            let delta = avgY - threeStartY
            if abs(delta) >= threeFingerSwipeThreshold {
                threeTriggered = true
                onThreeFingerSwipe?(delta > 0 ? .up : .down)
            }
        } else {
            // 少于 3 指（抬起）或超过 3 指时结束本次三指手势
            threeActive = false
            threeStartY = 0
            threeTriggered = false
        }
    }
}
