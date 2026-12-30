import AppKit
import SwiftUI

/// 给任意 SwiftUI 视图所在窗口加上三指上下滑窗口手势。
/// 下滑默认最小化、上滑默认关闭；宿主可通过 `overrideAction` 覆盖（返回 true 跳过默认动作）。
public struct WindowThreeFingerGesturesModifier: ViewModifier {
    let isEnabled: Bool
    let isActionEnabled: ((WindowGestureAction) -> Bool)?
    let overrideAction: ((WindowGestureAction) -> Bool)?

    public func body(content: Content) -> some View {
        content.background(
            ThreeFingerGestureMonitorView(
                isEnabled: isEnabled,
                isActionEnabled: isActionEnabled,
                overrideAction: overrideAction
            )
        )
    }
}

public extension View {
    /// 监听当前窗口的三指上/下滑（AppKit swipe 事件）。
    /// 不拦截鼠标点击，不影响 WebView/SwiftUI 内容交互。
    func windowThreeFingerGestures(
        isEnabled: Bool = true,
        isActionEnabled: ((WindowGestureAction) -> Bool)? = nil,
        overrideAction: ((WindowGestureAction) -> Bool)? = nil
    ) -> some View {
        modifier(WindowThreeFingerGesturesModifier(
            isEnabled: isEnabled,
            isActionEnabled: isActionEnabled,
            overrideAction: overrideAction
        ))
    }
}

private final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct ThreeFingerGestureMonitorView: NSViewRepresentable {
    let isEnabled: Bool
    let isActionEnabled: ((WindowGestureAction) -> Bool)?
    let overrideAction: ((WindowGestureAction) -> Bool)?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
            isActionEnabled: isActionEnabled,
            overrideAction: overrideAction
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = PassThroughView(frame: .zero)
        context.coordinator.hostView = view
        context.coordinator.install()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.update(
            isEnabled: isEnabled,
            isActionEnabled: isActionEnabled,
            overrideAction: overrideAction
        )
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    @MainActor
    final class Coordinator {
        weak var hostView: NSView?
        private var monitor: Any?
        private var isEnabled: Bool
        private let engine = WindowGestureEngine()

        init(
            isEnabled: Bool,
            isActionEnabled: ((WindowGestureAction) -> Bool)?,
            overrideAction: ((WindowGestureAction) -> Bool)?
        ) {
            self.isEnabled = isEnabled
            engine.isActionEnabled = isActionEnabled
            engine.onAction = overrideAction
        }

        func update(
            isEnabled: Bool,
            isActionEnabled: ((WindowGestureAction) -> Bool)?,
            overrideAction: ((WindowGestureAction) -> Bool)?
        ) {
            self.isEnabled = isEnabled
            engine.isActionEnabled = isActionEnabled
            engine.onAction = overrideAction
            if !isEnabled {
                engine.reset()
            }
        }

        func install() {
            guard monitor == nil else { return }
            engine.setTarget(LocalWindowTarget(windowProvider: { [weak self] in
                self?.hostView?.window
            }))
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.swipe]) { [weak self] event in
                guard let self else { return event }
                guard self.isEnabled,
                      let window = self.hostView?.window else { return event }
                if let eventWindow = event.window, eventWindow !== window { return event }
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
                return self.engine.handleSwipe(swipe) ? nil : event
            }
        }

        func remove() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            engine.reset()
        }
    }
}
