import AppKit

/// 双指张开进入全屏、捏合退出全屏的通用识别器。
@MainActor
public final class PinchFullScreenGesture {
    public var threshold: CGFloat
    public var isEnabled: () -> Bool

    private var accumulated: CGFloat = 0
    private var triggered = false
    private var resetWorkItem: DispatchWorkItem?

    public init(threshold: CGFloat = 0.20, isEnabled: @escaping () -> Bool = { true }) {
        self.threshold = threshold
        self.isEnabled = isEnabled
    }

    deinit {
        resetWorkItem?.cancel()
    }

    /// 处理一次 magnify 事件；返回 true 表示应消费事件。
    /// `onToggle` 参数为 true 表示进入了全屏，false 表示退出了全屏。
    @discardableResult
    public func handle(
        magnification: CGFloat,
        phase: NSEvent.Phase,
        window: NSWindow,
        onToggle: ((Bool) -> Void)? = nil
    ) -> Bool {
        guard isEnabled() else { return false }
        if phase == .began {
            cancelReset()
            resetState()
        }
        if phase == .ended || phase == .cancelled {
            cancelReset()
            resetState()
            return true
        }
        if !triggered {
            accumulated += magnification
            if abs(accumulated) >= threshold {
                triggered = true
                let fullScreen = WindowFullScreen.isFullScreen(window)
                if accumulated > 0 {
                    if !fullScreen {
                        window.toggleFullScreen(nil)
                        onToggle?(true)
                    }
                } else if fullScreen {
                    window.toggleFullScreen(nil)
                    onToggle?(false)
                }
            }
        }
        if phase.isEmpty {
            resetWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor in self?.resetState() }
            }
            resetWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
        }
        return true
    }

    public func reset() {
        cancelReset()
        resetState()
    }

    private func resetState() {
        accumulated = 0
        triggered = false
    }

    private func cancelReset() {
        resetWorkItem?.cancel()
        resetWorkItem = nil
    }
}
