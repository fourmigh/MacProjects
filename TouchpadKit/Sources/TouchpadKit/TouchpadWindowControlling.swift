import AppKit
import GestureKit
import PlayerKit

/// 触摸板窗口动作执行目标，复用 GestureKit 的 `WindowGestureAction` 语义。
@MainActor
public protocol TouchpadWindowControlling: AnyObject {
    func perform(_ action: WindowGestureAction)
}

/// 默认实现：全屏/最小化通过 GestureKit 的 `LocalWindowTarget` 操作宿主窗口；
/// 关闭动作交给宿主（WebFilm 绑定到关闭播放器，窗口保持打开）。
@MainActor
public final class DefaultTouchpadWindowController: TouchpadWindowControlling {
    private let target: WindowGestureTarget
    private let closePlayer: @MainActor () -> Void

    public init(
        windowProvider: @escaping @MainActor () -> NSWindow? = {
            NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first
        },
        closePlayer: @escaping @MainActor () -> Void = { PlayerHost.shared.close() }
    ) {
        self.target = LocalWindowTarget(windowProvider: windowProvider)
        self.closePlayer = closePlayer
    }

    public func perform(_ action: WindowGestureAction) {
        switch action {
        case .enterFullScreen, .exitFullScreen, .minimizeWindow:
            target.perform(action)
        case .closeWindow:
            closePlayer()
        }
    }
}
