import AppKit

/// 监听指定窗口进入/退出全屏通知。
@MainActor
public final class WindowFullScreenObserver {
    public var onChange: ((Bool) -> Void)?
    private let windowProvider: () -> NSWindow?
    private var observers: [NSObjectProtocol] = []

    public init(windowProvider: @escaping () -> NSWindow?) {
        self.windowProvider = windowProvider
        let center = NotificationCenter.default
        let enter = center.addObserver(
            forName: NSWindow.didEnterFullScreenNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self, let window = self.windowProvider(),
                      (note.object as? NSWindow) === window else { return }
                self.onChange?(true)
            }
        }
        let exit = center.addObserver(
            forName: NSWindow.didExitFullScreenNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self, let window = self.windowProvider(),
                      (note.object as? NSWindow) === window else { return }
                self.onChange?(false)
            }
        }
        observers = [enter, exit]
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func stop() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }
}
