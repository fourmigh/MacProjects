import AppKit
import Foundation
import GestureKit
import PlayerKit

/// 触摸板动作作用到的播放器目标。`PlayerSession` 自动满足该协议，测试可替换为假实现。
@MainActor
public protocol TouchpadPlayerTarget: AnyObject {
    var positionMs: Int64 { get }
    var durationMs: Int64 { get }
    func adjustBrightness(delta: Float)
    func adjustVolume(delta: Float)
    func seekFromGesture(toMs targetMs: Int64)
    func showGestureHint(_ text: String)
    func togglePlay()
}

extension PlayerSession: TouchpadPlayerTarget {}

/// 把解码后的触摸板动作分发给当前播放器、窗口和系统鼠标。
@MainActor
public final class TouchpadActionExecutor {
    public typealias PlayerProvider = @MainActor () -> TouchpadPlayerTarget?

    /// 由 `TouchpadConfig.current` 决定整屏宽度对应的进度时长，避免两端各写一份常量。
    public nonisolated static let defaultSeekRangeMs: Double =
        TouchpadConfig.current.seekRangeSeconds * 1_000

    private let playerProvider: PlayerProvider
    private let windowController: TouchpadWindowControlling
    private let mouseInjector: TouchpadMouseInjecting
    private let seekRangeMs: Double

    private var seeking = false
    private var seekStartMs: Int64 = 0
    private var seekTargetMs: Int64 = 0

    public init(
        playerProvider: @escaping PlayerProvider,
        windowController: TouchpadWindowControlling? = nil,
        mouseInjector: TouchpadMouseInjecting? = nil,
        seekRangeMs: Double = TouchpadActionExecutor.defaultSeekRangeMs
    ) {
        self.playerProvider = playerProvider
        self.windowController = windowController ?? DefaultTouchpadWindowController()
        self.mouseInjector = mouseInjector ?? CGEventMouseInjector()
        self.seekRangeMs = seekRangeMs
    }

    /// 便捷初始化：绑定宿主窗口与关闭播放器动作，其余使用默认实现。
    public convenience init(
        playerProvider: @escaping PlayerProvider,
        windowProvider: @escaping @MainActor () -> NSWindow?,
        closePlayer: @escaping @MainActor () -> Void,
        mouseInjector: TouchpadMouseInjecting? = nil,
        seekRangeMs: Double = TouchpadActionExecutor.defaultSeekRangeMs
    ) {
        self.init(
            playerProvider: playerProvider,
            windowController: DefaultTouchpadWindowController(
                windowProvider: windowProvider,
                closePlayer: closePlayer
            ),
            mouseInjector: mouseInjector,
            seekRangeMs: seekRangeMs
        )
    }

    public func execute(_ action: TouchpadAction) {
        switch action {
        case .brightnessDelta(let delta):
            playerProvider()?.adjustBrightness(delta: delta)
        case .volumeDelta(let delta):
            playerProvider()?.adjustVolume(delta: delta)
        case .seekBegin:
            guard let player = playerProvider() else {
                seeking = false
                return
            }
            seeking = true
            seekStartMs = player.positionMs
            seekTargetMs = seekStartMs
        case .seekMove(let ratio):
            guard seeking, let player = playerProvider() else { return }
            let clampedRatio = Double(min(max(ratio, -1), 1))
            let deltaMs = Int64((clampedRatio * seekRangeMs).rounded())
            let maxMs = player.durationMs > 0 ? player.durationMs : Int64.max / 2
            seekTargetMs = min(max(seekStartMs + deltaMs, 0), maxMs)
            showSeekHint(on: player)
        case .seekEnd(let commit):
            guard seeking else { return }
            seeking = false
            guard commit, let player = playerProvider() else { return }
            player.seekFromGesture(toMs: seekTargetMs)
        case .playPause:
            playerProvider()?.togglePlay()
        case .fullScreen(let enter):
            windowController.perform(enter ? .enterFullScreen : .exitFullScreen)
        case .minimizeWindow:
            windowController.perform(.minimizeWindow)
        case .closeWindow:
            windowController.perform(.closeWindow)
        case .mouseMove(let dx, let dy):
            mouseInjector.move(dx: dx, dy: dy)
        case .leftClick:
            mouseInjector.leftClick()
        case .rightClick:
            mouseInjector.rightClick()
        case .mouseScroll(let deltaX, let deltaY):
            mouseInjector.scroll(deltaX: deltaX, deltaY: deltaY)
        }
    }

    private func showSeekHint(on player: TouchpadPlayerTarget) {
        let diff = seekTargetMs - seekStartMs
        if diff >= 0 {
            player.showGestureHint(PlayerStrings.gestureSeekForward(formatDuration(diff)))
        } else {
            player.showGestureHint(PlayerStrings.gestureSeekBackward(formatDuration(-diff)))
        }
    }
}
