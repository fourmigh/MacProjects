import SwiftUI
import AppKit

/// 给任意 SwiftUI 视图所在窗口加上「双指张开/捏合切换全屏」。
public struct PinchToFullScreenModifier: ViewModifier {
    let isEnabled: Bool

    public func body(content: Content) -> some View {
        content.background(PinchFullScreenMonitorView(isEnabled: isEnabled))
    }
}

public extension View {
    /// 双指张开进入窗口标准全屏，捏合退出全屏。
    func pinchToToggleFullScreen(isEnabled: Bool = true) -> some View {
        modifier(PinchToFullScreenModifier(isEnabled: isEnabled))
    }
}

private struct PinchFullScreenMonitorView: NSViewRepresentable {
    let isEnabled: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.hostView = view
        context.coordinator.install()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.isEnabled = isEnabled
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    @MainActor
    final class Coordinator {
        weak var hostView: NSView?
        var isEnabled: Bool
        private let gesture = PinchFullScreenGesture()
        private var monitor: Any?

        init(isEnabled: Bool) {
            self.isEnabled = isEnabled
            gesture.isEnabled = { true }
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify]) { [weak self] event in
                guard let self else { return event }
                guard self.isEnabled, let window = self.hostView?.window else { return event }
                if let eventWindow = event.window, eventWindow !== window { return event }
                let consumed = self.gesture.handle(
                    magnification: event.magnification,
                    phase: event.phase,
                    window: window
                )
                return consumed ? nil : event
            }
        }

        func remove() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            gesture.reset()
        }
    }
}
