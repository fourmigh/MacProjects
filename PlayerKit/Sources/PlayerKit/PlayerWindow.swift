import AppKit
import AVFoundation
import AVKit
import Combine
import CoreImage
import SwiftUI
import LayoutKit

/// 一次内置播放会话：管理 AVPlayer、播放列表切集、进度回传。
@MainActor
public final class PlayerSession: ObservableObject {
    public let title: String
    public let historyKey: String
    public let referer: String
    public let episodes: [PlayerEpisode]
    public let player = AVPlayer()

    @Published public var currentIndex: Int
    @Published public var isPlaying = false
    @Published public var positionMs: Int64 = 0
    @Published public var durationMs: Int64 = 0
    @Published public var speed: Float = 1.0 {
        didSet {
            player.defaultRate = speed
            if isPlaying { player.rate = speed }
        }
    }
    @Published public var downloadStatus: DownloadStatus = .none
    @Published public var errorText: String?
    @Published public var isWaitingForDownload = true
    @Published public var volume: Float = 1.0 {
        didSet {
            let clamped = min(max(volume, 0), 1)
            if abs(clamped - volume) > 0.0001 {
                volume = clamped
                return
            }
            player.volume = clamped
            PlayerPreferences.shared.volume = clamped
        }
    }
    @Published public var brightness: Float = 1.0 {
        didSet {
            let clamped = min(max(brightness, 0), 1)
            if abs(clamped - brightness) > 0.0001 {
                brightness = clamped
                return
            }
            PlayerPreferences.shared.brightness = clamped
        }
    }
    @Published public var gestureHint: String?
    @Published public var isFullscreen = false
    @Published public var isPictureInPictureActive = false
    /// 顶部栏与原生控制/进度条统一显示状态；3 秒无操作自动隐藏。
    @Published public var controlsVisible = true {
        didSet {
            if oldValue != controlsVisible {
                applyControlsVisibility()
                updateCursorVisibility()
            }
        }
    }

    public var onClose: (() -> Void)?

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var frameOutput: AVPlayerItemVideoOutput?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var volumeObservation: NSKeyValueObservation?
    private var downloadCancellable: AnyCancellable?
    private var lastReportMs: Int64 = 0
    private var pendingSeekMs: Int64 = 0
    private var started = false
    private var gestureHintWorkItem: DispatchWorkItem?
    private var controlsHideWorkItem: DispatchWorkItem?
    private var cursorHidden = false
    private var cursorObservers: [NSObjectProtocol] = []
    private var lastDoubleTapAt: TimeInterval = 0
    /// 当前手指在触控板上的平均归一化 x（0 最左，1 最右），由触摸跟踪视图更新。
    var trackpadTouchX: CGFloat?
    /// 由 AVPlayerViewRepresentable 绑定，用来直接控制原生控制栏显示/隐藏。
    weak var playerView: AVPlayerView?
    var pictureInPictureController: PlayerPictureInPictureController?

    public init(
        url: String,
        title: String,
        episodeName: String,
        historyKey: String,
        episodeKey: String,
        referer: String,
        startMs: Int64,
        episodes: [PlayerEpisode]
    ) {
        self.title = title
        self.historyKey = historyKey
        self.referer = referer
        var list = episodes
        if list.isEmpty {
            list = [PlayerEpisode(
                key: episodeKey,
                name: episodeName.isEmpty ? title : episodeName,
                url: url,
                historyKey: historyKey
            )]
        }
        self.episodes = list
        var index = list.firstIndex(where: { ep in
            ep.key == episodeKey && (ep.historyKey.isEmpty || historyKey.isEmpty || ep.historyKey == historyKey)
        })
        if index == nil {
            index = list.firstIndex(where: { $0.url == url })
        }
        self.currentIndex = index ?? 0
        self.pendingSeekMs = startMs
        let prefs = PlayerPreferences.shared
        self._volume = Published(initialValue: min(max(prefs.volume, 0), 1))
        self._brightness = Published(initialValue: min(max(prefs.brightness, 0), 1))
        self.player.volume = self.volume

        observePlayer()
        observeCursorSafety()
        loadCurrent(autoPlay: true)
        observeDownloads()
        showControls(autoHideAfter: 3.0)
    }

    public var currentEpisode: PlayerEpisode? {
        guard episodes.indices.contains(currentIndex) else { return nil }
        return episodes[currentIndex]
    }

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                self?.tick(time: time)
            }
        }
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let playing = player.timeControlStatus == .playing
            Task { @MainActor in
                guard let self else { return }
                if self.isPlaying != playing {
                    self.isPlaying = playing
                    if !playing {
                        self.reportProgress(force: true)
                        self.showControls(autoHideAfter: 3.0)
                    }
                }
            }
        }
        // 系统控制栏或其他途径改了 AVPlayer.volume 时同步并记住
        volumeObservation = player.observe(\.volume, options: [.new]) { [weak self] player, _ in
            let value = player.volume
            Task { @MainActor in
                guard let self else { return }
                if abs(self.volume - value) > 0.001 {
                    self.volume = value
                }
            }
        }
    }

    private func observeDownloads() {
        downloadCancellable = VideoDownloadManager.shared.$records
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.refreshDownloadStatus() }
            }
    }

    private func refreshDownloadStatus() {
        guard let url = currentEpisode?.url else { return }
        downloadStatus = VideoDownloadManager.shared.status(for: url)
    }

    /// 只使用本地服务播放；缺少下载任务时兜底创建，不会回退远端直链。
    private func localPlaybackURL(for episode: PlayerEpisode) -> URL? {
        let manager = VideoDownloadManager.shared
        manager.setReferer(referer)
        if let existing = manager.record(for: episode.url) {
            if existing.state == "paused" || existing.state == "failed" {
                let id = manager.enqueue(url: episode.url, title: title, episode: episode.name)
                manager.focus(id: id)
            }
            return manager.localPlaybackURL(for: episode.url)
        }
        let id = manager.enqueue(url: episode.url, title: title, episode: episode.name)
        manager.focus(id: id)
        return manager.localPlaybackURL(for: episode.url)
    }

    private func loadCurrent(autoPlay: Bool) {
        guard let episode = currentEpisode else { return }
        endObserver.map { NotificationCenter.default.removeObserver($0) }
        statusObservation?.invalidate()
        errorText = nil
        isWaitingForDownload = true
        refreshDownloadStatus()
        started = false
        showControls(autoHideAfter: 0)

        guard let localURL = localPlaybackURL(for: episode) else {
            errorText = PlayerStrings.playerLocalServerError
            isWaitingForDownload = false
            player.replaceCurrentItem(with: nil)
            return
        }

        let asset = AVURLAsset(url: localURL)
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(output)
        frameOutput = output
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                switch item.status {
                case .readyToPlay:
                    if !self.started {
                        self.started = true
                        self.isWaitingForDownload = false
                        self.applyPendingSeekAndPlay()
                        self.showControls(autoHideAfter: 3.0)
                    }
                case .failed:
                    self.isWaitingForDownload = false
                    self.errorText = item.error?.localizedDescription ?? PlayerStrings.playerStatusFailed
                    self.showControls(autoHideAfter: 0)
                default:
                    break
                }
            }
        }
        player.replaceCurrentItem(with: item)
        player.defaultRate = speed

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handlePlaybackEnd() }
        }

        if autoPlay {
            player.play()
            player.rate = speed
        }
    }

    private func applyPendingSeekAndPlay() {
        let seekMs = pendingSeekMs
        pendingSeekMs = 0
        if seekMs > 0 {
            player.seek(
                to: CMTime(seconds: Double(seekMs) / 1000.0, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.player.play()
                    self.player.rate = self.speed
                }
            }
        } else {
            player.play()
            player.rate = speed
        }
    }

    private func tick(time: CMTime) {
        let seconds = time.seconds
        if seconds.isFinite {
            positionMs = Int64(seconds * 1000)
        }
        if let duration = player.currentItem?.duration.seconds, duration.isFinite, duration > 0 {
            durationMs = Int64(duration * 1000)
        }
        let playing = player.timeControlStatus == .playing
        if isPlaying != playing {
            isPlaying = playing
            if !playing { reportProgress(force: true) }
        }
        if playing && isWaitingForDownload {
            isWaitingForDownload = false
        }
        if positionMs - lastReportMs >= 5000 {
            reportProgress(force: true)
        }
    }

    private func reportProgress(force: Bool) {
        guard let episode = currentEpisode, durationMs > 0 else { return }
        if !force && abs(positionMs - lastReportMs) < 1000 { return }
        lastReportMs = positionMs
        PlayerEvents.listener?.onProgress(
            key: historyKey,
            episodeKey: episode.key,
            episodeName: episode.name,
            positionMs: positionMs,
            durationMs: durationMs
        )
    }

    private func handlePlaybackEnd() {
        reportProgress(force: true)
        guard currentIndex + 1 < episodes.count else {
            isPlaying = false
            return
        }
        switchTo(index: currentIndex + 1, startMs: 0, notify: true)
    }

    public func switchTo(index: Int, startMs: Int64 = 0, notify: Bool = true) {
        guard episodes.indices.contains(index) else { return }
        reportProgress(force: true)
        currentIndex = index
        pendingSeekMs = startMs
        lastReportMs = 0
        if let episode = currentEpisode {
            PlayerEvents.prepareEpisode?(historyKey, episode.key, episode.name, episode.url)
            if notify {
                PlayerEvents.listener?.onEpisodeChanged(
                    key: historyKey,
                    episodeKey: episode.key,
                    episodeName: episode.name
                )
            }
        }
        loadCurrent(autoPlay: true)
    }

    public func retryCurrent() {
        guard let episode = currentEpisode else { return }
        let manager = VideoDownloadManager.shared
        manager.setReferer(referer)
        let id = manager.enqueue(url: episode.url, title: title, episode: episode.name)
        manager.focus(id: id)
        loadCurrent(autoPlay: true)
    }

    public func resumeCurrentDownload() {
        guard let episode = currentEpisode,
              let record = VideoDownloadManager.shared.record(for: episode.url) else { return }
        VideoDownloadManager.shared.resume(id: record.id)
        VideoDownloadManager.shared.focus(id: record.id)
    }

    func togglePictureInPicture() {
        guard let controller = pictureInPictureController else { return }
        let wasActive = controller.isActive
        controller.toggle()
        // 状态以 delegate 回调为准，这里先做 UI 即时反馈
        if wasActive {
            isPictureInPictureActive = false
        } else {
            isPictureInPictureActive = controller.isActive
        }
    }

    public func adjustVolume(delta: Float) {
        let next = min(max(volume + delta, 0), 1)
        if abs(next - volume) < 0.0005 { return }
        volume = next
        showGestureHint(PlayerStrings.gestureVolume(Int((next * 100).rounded())))
    }

    public func adjustBrightness(delta: Float) {
        let next = min(max(brightness + delta, 0), 1)
        if abs(next - brightness) < 0.0005 { return }
        brightness = next
        showGestureHint(PlayerStrings.gestureBrightness(Int((next * 100).rounded())))
    }

    func showGestureHint(_ text: String) {
        gestureHint = text
        gestureHintWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                if self?.gestureHint == text {
                    self?.gestureHint = nil
                }
            }
        }
        gestureHintWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: item)
    }

    /// 把统一的 controlsVisible 状态应用到 AVPlayerView 原生控制栏。
    /// 隐藏时直接把 controlsStyle 设为 .none（KVC canHideControls 在暂停时不可靠）；
    /// 显示时恢复 .inline 并强制展示控制面板，之后由我们的 3 秒计时器隐藏。
    func applyControlsVisibility() {
        guard let view = playerView else { return }
        if controlsVisible {
            if view.controlsStyle != .inline {
                view.controlsStyle = .inline
            }
            if view.responds(to: NSSelectorFromString("setCanHideControls:")) {
                view.setValue(false, forKey: "canHideControls")
            }
        } else {
            if view.controlsStyle != .none {
                view.controlsStyle = .none
            }
        }
    }

    private func observeCursorSafety() {
        let center = NotificationCenter.default
        let resignApp = center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.showCursor() }
        }
        let resignWindow = center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in
                guard let self, let window = self.playerView?.window, (note.object as? NSWindow) === window else { return }
                self.showCursor()
            }
        }
        cursorObservers = [resignApp, resignWindow]
    }

    private func updateCursorVisibility() {
        let shouldHide = !controlsVisible && !isWaitingForDownload && errorText == nil && NSApp.isActive
        if shouldHide {
            hideCursorIfNeeded()
        } else {
            showCursor()
        }
    }

    private func hideCursorIfNeeded() {
        guard !cursorHidden else { return }
        guard NSApp.isActive,
              let window = playerView?.window,
              window.isKeyWindow else { return }
        NSCursor.hide()
        cursorHidden = true
    }

    private func showCursor() {
        guard cursorHidden else { return }
        NSCursor.unhide()
        cursorHidden = false
    }

    /// 显示控制栏/顶部栏并重置自动隐藏计时；delay<=0 表示保持显示。
    func showControls(autoHideAfter delay: TimeInterval = 3.0) {
        controlsHideWorkItem?.cancel()
        controlsHideWorkItem = nil
        if !controlsVisible {
            controlsVisible = true
        } else {
            applyControlsVisibility()
        }
        guard delay > 0 else { return }
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // 等待下载或出错时保持控制栏可见，方便操作关闭/重试
                if self.isWaitingForDownload || self.errorText != nil { return }
                if case .failed = self.downloadStatus { return }
                self.controlsVisible = false
            }
        }
        controlsHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// 横滑手势结束时跳转到目标位置（单位毫秒）。
    func seekFromGesture(toMs targetMs: Int64) {
        let maxMs = durationMs > 0 ? durationMs : targetMs
        let target = min(max(targetMs, 0), maxMs)
        let wasPlaying = isPlaying
        let time = CMTime(seconds: Double(target) / 1000.0, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if wasPlaying {
                    self.player.play()
                    self.player.rate = self.speed
                }
            }
        }
        positionMs = target
    }

    public func togglePlay() {
        let playing = player.timeControlStatus == .playing || isPlaying
        if playing {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            player.rate = speed
            isPlaying = true
        }
    }

    /// 触控板双击 / 鼠标双击：暂停或继续播放，并显示 HUD（做去重避免触摸与点击双触发）。
    func triggerDoubleTapGesture() {
        guard PlayerPreferences.shared.gestureDoubleTapEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastDoubleTapAt < 0.35 { return }
        lastDoubleTapAt = now
        let playing = player.timeControlStatus == .playing || isPlaying
        togglePlay()
        showGestureHint(playing ? PlayerStrings.gesturePause : PlayerStrings.gesturePlay)
        showControls(autoHideAfter: 3.0)
    }

    /// 截取当前播放帧并保存最后播放快照，供宿主搜索页背景和续播使用。
    func captureLastFrame() {
        guard !historyKey.isEmpty else { return }
        let time = player.currentTime()
        let seconds = time.seconds
        let currentMs: Int64 = (seconds.isFinite && seconds >= 0) ? Int64(seconds * 1000) : positionMs
        let effectivePosition = currentMs > 0 ? currentMs : positionMs
        var effectiveDuration = durationMs
        if let total = player.currentItem?.duration.seconds, total.isFinite, total > 0 {
            effectiveDuration = Int64(total * 1000)
        }
        let image = captureCurrentFrameImage()
        let snapshot = LastPlaybackSnapshot(
            historyKey: historyKey,
            episodeKey: currentEpisode?.key ?? "",
            episodeName: currentEpisode?.name ?? "",
            title: title,
            positionMs: effectivePosition,
            durationMs: effectiveDuration,
            averageLuminance: image.map { PlayerLastFrameStore.averageLuminance(of: $0) } ?? 0,
            capturedAt: Int64(Date().timeIntervalSince1970 * 1000)
        )
        PlayerLastFrameStore.shared.save(image: image, snapshot: snapshot)
    }

    private func captureCurrentFrameImage() -> CGImage? {
        let time = player.currentTime()
        if let output = frameOutput,
           output.hasNewPixelBuffer(forItemTime: time),
           let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
            let ciImage = CIImage(cvPixelBuffer: buffer)
            let context = CIContext(options: nil)
            if let cg = context.createCGImage(ciImage, from: ciImage.extent) {
                return cg
            }
        }
        if let asset = player.currentItem?.asset {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
            if let cg = try? generator.copyCGImage(at: time, actualTime: nil) {
                return cg
            }
        }
        return nil
    }

    public func stop() {
        reportProgress(force: true)
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        endObserver.map { NotificationCenter.default.removeObserver($0) }
        statusObservation?.invalidate()
        timeControlObservation?.invalidate()
        volumeObservation?.invalidate()
        downloadCancellable?.cancel()
        gestureHintWorkItem?.cancel()
        controlsHideWorkItem?.cancel()
        frameOutput = nil
        showCursor()
        for observer in cursorObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        cursorObservers.removeAll()
        gestureHint = nil
        player.replaceCurrentItem(with: nil)
    }
}

/// 监听主窗口内的触控板双指滚动：左半边亮度、右半边音量。
struct PlayerGestureMonitorView: NSViewRepresentable {
    let session: PlayerSession

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.hostView = view
        context.coordinator.install()
        context.coordinator.enableMouseMovedEvents()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.session = session
        context.coordinator.hostView = nsView
        context.coordinator.enableMouseMovedEvents()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    @MainActor
    final class Coordinator: NSObject {
        enum Mode {
            case none
            case brightness
            case volume
            case seek
            case ignore
        }

        var session: PlayerSession
        weak var hostView: NSView?
        private var monitor: Any?
        private var globalMonitor: Any?
        private var fullscreenObservers: [NSObjectProtocol] = []
        private var mode: Mode = .none
        private var pinchAccumulated: CGFloat = 0
        private var pinchTriggered = false
        private var pinchResetWorkItem: DispatchWorkItem?
        private var startedLeftHalf = false
        private var totalDX: CGFloat = 0
        private var totalDY: CGFloat = 0
        private var brightnessAccumulator: Float = 0
        private var volumeAccumulator: Float = 0
        private var seekStartMs: Int64 = 0
        private var seekTargetMs: Int64 = 0
        private var contentWidth: CGFloat = 1
        private var finishWorkItem: DispatchWorkItem?

        init(session: PlayerSession) {
            self.session = session
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            if let globalMonitor {
                NSEvent.removeMonitor(globalMonitor)
            }
            for observer in fullscreenObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            pinchResetWorkItem?.cancel()
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.scrollWheel, .magnify, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .mouseMoved]
            ) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
                let clicks = event.clickCount
                guard clicks >= 2 else { return }
                Task { @MainActor in
                    guard let self, NSApp.isActive else { return }
                    self.session.triggerDoubleTapGesture()
                }
            }
            let center = NotificationCenter.default
            let enter = center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: nil, queue: .main) { [weak self] note in
                Task { @MainActor in
                    guard let self, let window = self.hostView?.window, (note.object as? NSWindow) === window else { return }
                    self.session.isFullscreen = true
                }
            }
            let exit = center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main) { [weak self] note in
                Task { @MainActor in
                    guard let self, let window = self.hostView?.window, (note.object as? NSWindow) === window else { return }
                    self.session.isFullscreen = false
                }
            }
            fullscreenObservers = [enter, exit]
        }

        func remove() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            if let globalMonitor {
                NSEvent.removeMonitor(globalMonitor)
                self.globalMonitor = nil
            }
            for observer in fullscreenObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            fullscreenObservers.removeAll()
            pinchResetWorkItem?.cancel()
            pinchResetWorkItem = nil
        }

        func enableMouseMovedEvents() {
            if let window = hostView?.window {
                window.acceptsMouseMovedEvents = true
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.hostView?.window?.acceptsMouseMovedEvents = true
                }
            }
        }

        /// 从滚动事件关联的触摸点里取手指在触控板上的归一化 x（0 最左，1 最右）。
        private static func trackpadPositionX(for event: NSEvent) -> CGFloat? {
            let touches = event.touches(matching: .touching, in: nil)
            guard !touches.isEmpty else { return nil }
            let xs = touches.map { $0.normalizedPosition.x }
            guard !xs.isEmpty else { return nil }
            return xs.reduce(0, +) / CGFloat(xs.count)
        }

        private func resetGesture() {
            finishWorkItem?.cancel()
            finishWorkItem = nil
            mode = .none
            totalDX = 0
            totalDY = 0
            brightnessAccumulator = 0
            volumeAccumulator = 0
            seekTargetMs = 0
        }

        private func finishGesture(commitSeek: Bool) {
            if mode == .seek, commitSeek {
                session.seekFromGesture(toMs: seekTargetMs)
            }
            resetGesture()
        }

        private func resetPinch() {
            pinchAccumulated = 0
            pinchTriggered = false
        }

        private func handlePinch(_ event: NSEvent, window: NSWindow) -> NSEvent? {
            guard PlayerPreferences.shared.gesturePinchFullScreenEnabled else { return event }
            if event.phase == .began {
                pinchResetWorkItem?.cancel()
                pinchResetWorkItem = nil
                resetPinch()
            }
            if event.phase == .ended || event.phase == .cancelled {
                pinchResetWorkItem?.cancel()
                pinchResetWorkItem = nil
                resetPinch()
                return nil
            }
            if !pinchTriggered {
                pinchAccumulated += event.magnification
                if abs(pinchAccumulated) >= 0.20 {
                    pinchTriggered = true
                    let fullscreen = window.styleMask.contains(.fullScreen) || session.isFullscreen
                    if pinchAccumulated > 0 {
                        if !fullscreen {
                            window.toggleFullScreen(nil)
                            session.showControls(autoHideAfter: 3.0)
                        }
                    } else if fullscreen {
                        window.toggleFullScreen(nil)
                        session.showControls(autoHideAfter: 3.0)
                    }
                }
            }
            if event.phase.isEmpty {
                pinchResetWorkItem?.cancel()
                let item = DispatchWorkItem { [weak self] in
                    Task { @MainActor in self?.resetPinch() }
                }
                pinchResetWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
            }
            return nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            if event.type == .magnify {
                guard let window = hostView?.window else { return event }
                if let eventWindow = event.window, eventWindow !== window { return event }
                return handlePinch(event, window: window)
            }
            if event.type == .mouseMoved {
                session.showControls(autoHideAfter: 3.0)
                return event
            }
            if event.type == .leftMouseDragged {
                session.showControls(autoHideAfter: 3.0)
                return event
            }
            if event.type == .rightMouseDown {
                session.showControls(autoHideAfter: 3.0)
                return event
            }
            if event.type == .leftMouseDown {
                session.showControls(autoHideAfter: 3.0)
                if event.clickCount >= 2 {
                    session.triggerDoubleTapGesture()
                    return nil
                }
                return event
            }
            guard let window = hostView?.window,
                  event.window === window,
                  let contentView = window.contentView else {
                return event
            }
            let bounds = contentView.bounds
            var point = contentView.convert(event.locationInWindow, from: nil)
            if point.x < 0 || point.x > bounds.width || point.y < 0 || point.y > bounds.height {
                point = contentView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            }
            // 顶部栏保留给控件点击，不响应手势
            if point.y > bounds.height - 56 {
                return event
            }
            // 只处理触控板精确滚动
            guard event.hasPreciseScrollingDeltas else { return event }
            // 忽略惯性阶段
            if !event.momentumPhase.isEmpty {
                return nil
            }
            if event.phase == .ended || event.phase == .cancelled {
                finishGesture(commitSeek: event.phase == .ended)
                return nil
            }
            if event.phase.isEmpty {
                // 有些设备不带 phase，用短暂延时模拟手势结束
                finishWorkItem?.cancel()
                let item = DispatchWorkItem { [weak self] in
                    Task { @MainActor in
                        self?.finishGesture(commitSeek: true)
                    }
                }
                finishWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
            }
            let inverted = event.isDirectionInvertedFromDevice
            let deltaY = inverted ? -event.scrollingDeltaY : event.scrollingDeltaY
            // 横向：向右滑快进、向左滑快退（与系统自然滚动方向补偿后取反）
            let deltaX = inverted ? event.scrollingDeltaX : -event.scrollingDeltaX
            if deltaX == 0 && deltaY == 0 { return nil }

            session.showControls(autoHideAfter: 3.0)
            let prefs = PlayerPreferences.shared
            let justStarted = mode == .none
            if justStarted {
                totalDX += deltaX
                totalDY += deltaY
                contentWidth = max(bounds.width, 1)
                guard abs(totalDX) >= 6 || abs(totalDY) >= 6 else { return nil }
                if abs(totalDX) > abs(totalDY) {
                    if prefs.gestureSeekEnabled && session.durationMs > 0 {
                        mode = .seek
                        seekStartMs = session.positionMs
                        seekTargetMs = seekStartMs
                    } else {
                        mode = .ignore
                    }
                } else {
                    // 优先用触摸跟踪视图记录的触控板物理左右半边；拿不到触摸点时回退到鼠标指针位置
                    if let touchX = session.trackpadTouchX {
                        startedLeftHalf = touchX < 0.5
                    } else if let touchX = Self.trackpadPositionX(for: event),
                              touchX > 0.02, touchX < 0.98 {
                        startedLeftHalf = touchX < 0.5
                    } else {
                        startedLeftHalf = point.x < bounds.width / 2
                    }
                    if startedLeftHalf {
                        mode = prefs.gestureBrightnessEnabled ? .brightness : .ignore
                    } else {
                        mode = prefs.gestureVolumeEnabled ? .volume : .ignore
                    }
                }
            }

            switch mode {
            case .brightness:
                brightnessAccumulator += Float(deltaY) / 240.0
                if abs(brightnessAccumulator) >= 0.02 {
                    session.adjustBrightness(delta: brightnessAccumulator)
                    brightnessAccumulator = 0
                }
            case .volume:
                volumeAccumulator += Float(deltaY) / 240.0
                if abs(volumeAccumulator) >= 0.02 {
                    session.adjustVolume(delta: volumeAccumulator)
                    volumeAccumulator = 0
                }
            case .seek:
                if !justStarted {
                    totalDX += deltaX
                }
                let rangeMs: Double = 120_000
                let deltaMs = Int64((Double(totalDX / contentWidth) * rangeMs).rounded())
                let duration = max(session.durationMs, 1)
                seekTargetMs = min(max(seekStartMs + deltaMs, 0), duration)
                let diff = seekTargetMs - seekStartMs
                if diff >= 0 {
                    session.showGestureHint(PlayerStrings.gestureSeekForward(formatDuration(diff)))
                } else {
                    session.showGestureHint(PlayerStrings.gestureSeekBackward(formatDuration(-diff)))
                }
            case .ignore, .none:
                break
            }
            return nil
        }
    }
}

/// 自定义画中画控制：用独立的 AVPlayerLayer 驱动 AVPictureInPictureController，
/// 这样不需要 AVPlayerView 左上角的原生画中画按钮。
@MainActor
final class PlayerPictureInPictureController: NSObject, @preconcurrency AVPictureInPictureControllerDelegate {
    private weak var session: PlayerSession?
    private let hostView = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
    private let playerLayer = AVPlayerLayer()
    private var controller: AVPictureInPictureController?

    init(session: PlayerSession) {
        self.session = session
        super.init()
        hostView.wantsLayer = true
        playerLayer.player = session.player
        playerLayer.videoGravity = .resizeAspect
        playerLayer.frame = hostView.bounds
        hostView.layer?.addSublayer(playerLayer)
    }

    var isActive: Bool {
        controller?.isPictureInPictureActive ?? false
    }

    func attach(to view: NSView) {
        if hostView.superview !== view {
            hostView.removeFromSuperview()
            hostView.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
            view.addSubview(hostView)
            playerLayer.frame = hostView.bounds
        }
    }

    func toggle() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        if controller == nil {
            guard let created = AVPictureInPictureController(playerLayer: playerLayer) else { return }
            created.delegate = self
            controller = created
        }
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        }
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        session?.isPictureInPictureActive = true
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        session?.isPictureInPictureActive = false
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        session?.isPictureInPictureActive = false
    }
}

/// 透明触摸跟踪视图：只读取触控板手指的物理位置（不拦截鼠标点击，滚动由局部监听处理）。
final class PlayerTrackpadTouchView: NSView {
    var onTouchX: ((CGFloat?) -> Void)?
    var onDoubleTap: (() -> Void)?

    private var tapStartTime: TimeInterval?
    private var tapStartCenter: NSPoint?
    private var tapMaxMovement: CGFloat = 0
    private var tapMaxCount = 0
    private var lastTapEndTime: TimeInterval?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureTouchAcceptance()
    }

    required init?(coder: NSCoder) {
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

    override func touchesBegan(with event: NSEvent) {
        updateTouches(event)
    }

    override func touchesMoved(with event: NSEvent) {
        updateTouches(event)
    }

    override func touchesEnded(with event: NSEvent) {
        updateTouches(event)
    }

    override func touchesCancelled(with event: NSEvent) {
        updateTouches(event)
    }

    private func updateTouches(_ event: NSEvent) {
        let touching = event.touches(matching: .touching, in: self)
        let positions = touching.map { $0.normalizedPosition }
        let xs = positions.map { $0.x }
        onTouchX?(xs.isEmpty ? nil : xs.reduce(0, +) / CGFloat(xs.count))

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
        if let startCenter = tapStartCenter, let _ = tapStartTime {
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
}

/// 把 AVPlayerView（系统原生控制栏）嵌进 SwiftUI；亮度的黑色遮罩放在视频与控件之间，不压暗控件。
struct AVPlayerViewRepresentable: NSViewRepresentable {
    let session: PlayerSession
    let dimOpacity: Double

    private var player: AVPlayer { session.player }

    final class Coordinator {
        var dimView: NSView?
        var touchView: PlayerTrackpadTouchView?
        var pipController: PlayerPictureInPictureController?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        // 左上角原生按钮全部关闭：全屏和画中画由顶栏自定义按钮接管，隔空播放不需要
        view.allowsPictureInPicturePlayback = false
        view.showsFullScreenToggleButton = false
        view.showsSharingServiceButton = false
        player.allowsExternalPlayback = false
        session.playerView = view
        session.applyControlsVisibility()
        if let overlay = view.contentOverlayView {
            let dim = NSView(frame: overlay.bounds)
            dim.wantsLayer = true
            dim.autoresizingMask = [.width, .height]
            dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(CGFloat(dimOpacity)).cgColor
            overlay.addSubview(dim)
            context.coordinator.dimView = dim

            let touch = PlayerTrackpadTouchView(frame: overlay.bounds)
            touch.autoresizingMask = [.width, .height]
            touch.onTouchX = { [weak session] x in
                session?.trackpadTouchX = x
            }
            touch.onDoubleTap = { [weak session] in
                session?.triggerDoubleTapGesture()
            }
            overlay.addSubview(touch)
            context.coordinator.touchView = touch

            let pip = PlayerPictureInPictureController(session: session)
            pip.attach(to: overlay)
            context.coordinator.pipController = pip
            session.pictureInPictureController = pip
        }
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
        if session.playerView !== nsView {
            session.playerView = nsView
        }
        session.applyControlsVisibility()
        if let overlay = nsView.contentOverlayView {
            if context.coordinator.dimView == nil {
                let dim = NSView(frame: overlay.bounds)
                dim.wantsLayer = true
                dim.autoresizingMask = [.width, .height]
                overlay.addSubview(dim)
                context.coordinator.dimView = dim
            }
            if context.coordinator.touchView == nil {
                let touch = PlayerTrackpadTouchView(frame: overlay.bounds)
                touch.autoresizingMask = [.width, .height]
                touch.onTouchX = { [weak session] x in
                    session?.trackpadTouchX = x
                }
                touch.onDoubleTap = { [weak session] in
                    session?.triggerDoubleTapGesture()
                }
                overlay.addSubview(touch)
                context.coordinator.touchView = touch
            }
            if context.coordinator.pipController == nil {
                let pip = PlayerPictureInPictureController(session: session)
                pip.attach(to: overlay)
                context.coordinator.pipController = pip
                session.pictureInPictureController = pip
            } else {
                context.coordinator.pipController?.attach(to: overlay)
            }
            context.coordinator.dimView?.frame = overlay.bounds
            context.coordinator.touchView?.frame = overlay.bounds
            context.coordinator.dimView?.layer?.backgroundColor = NSColor.black.withAlphaComponent(CGFloat(dimOpacity)).cgColor
        }
    }
}

/// 嵌入式播放器视图：由宿主放在主窗口里，不再创建独立 NSWindow。
public struct PlayerView: View {
    @ObservedObject public var session: PlayerSession
    @ObservedObject private var layout = LayoutMetrics.shared

    public init(session: PlayerSession) {
        self._session = ObservedObject(wrappedValue: session)
    }

    private var statusText: String? {
        switch session.downloadStatus {
        case .preparing:
            return PlayerStrings.playerStatusPreparing
        case .downloading(let percent, _):
            return PlayerStrings.playerStatusDownloading(Int(percent * 100))
        case .paused:
            return PlayerStrings.playerStatusPaused
        case .failed:
            return PlayerStrings.playerStatusFailed
        case .completed:
            return PlayerStrings.playerStatusLocal
        default:
            return nil
        }
    }

    private var failedDownloadText: String? {
        if case .failed(let message) = session.downloadStatus {
            return message.isEmpty ? PlayerStrings.playerStatusFailed : message
        }
        return nil
    }

    private func speedLabel(_ value: Float) -> String {
        let rounded = (value * 100).rounded() / 100
        if abs(rounded - rounded.rounded()) < 0.001 {
            return "\(Int(rounded))x"
        }
        return "\(rounded)x"
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Color.black
            AVPlayerViewRepresentable(
                session: session,
                dimOpacity: Double((1 - min(max(session.brightness, 0), 1)) * 0.95)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            PlayerGestureMonitorView(session: session)
                .frame(width: 0, height: 0)

            if session.controlsVisible {
                topBar
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(2)
            }

            if let hint = session.gestureHint {
                Text(hint)
                    .font(.system(size: layout.font(.title3, player: true), weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, layout.padding(16, player: true))
                    .padding(.vertical, layout.padding(9, player: true))
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .padding(.top, layout.size(64, player: true))
                    .allowsHitTesting(false)
            }

            if let failed = failedDownloadText {
                errorOverlay(message: failed)
            } else if let error = session.errorText {
                errorOverlay(message: error)
            } else if session.isWaitingForDownload {
                waitingOverlay
            }
        }
        .background(Color.black)
        .animation(.easeInOut(duration: 0.2), value: session.controlsVisible)
    }

    private var topBar: some View {
        topBarContent
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.white)
    }

    private var topBarContent: some View {
        HStack(spacing: layout.spacing(12, player: true)) {
            // 左侧信息区：只占剩余空间并裁剪，片名过长时尾部省略，不覆盖右侧控件
            HStack(spacing: layout.spacing(8, player: true)) {
                VStack(alignment: .leading, spacing: layout.spacing(2, player: true)) {
                    Text(session.title)
                        .font(.system(size: layout.font(.headline, player: true), weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let episode = session.currentEpisode {
                        Text(episode.name)
                            .font(.system(size: layout.font(.caption, player: true)))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let statusText {
                    Text(statusText)
                        .font(.system(size: layout.font(.caption, player: true)))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, layout.padding(8, player: true))
                        .padding(.vertical, layout.padding(3, player: true))
                        .background(Color.white.opacity(0.12), in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .layoutPriority(0)

            // 右侧控件固定尺寸且更高优先级，始终完整显示在左侧之上；按钮尺寸接近原生控制条
            HStack(spacing: layout.spacing(8, player: true)) {
                HStack(spacing: layout.spacing(5, player: true)) {
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: layout.smallIconSize(player: true), weight: .medium))
                    Slider(
                        value: Binding(
                            get: { Double(session.brightness) },
                            set: { session.brightness = Float($0) }
                        ),
                        in: 0...1
                    )
                    .frame(width: layout.size(72, player: true))
                    .controlSize(.regular)
                    .help(PlayerStrings.playerBrightness)
                }
                HStack(spacing: layout.spacing(5, player: true)) {
                    Image(systemName: session.volume <= 0.005 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: layout.smallIconSize(player: true), weight: .medium))
                    Slider(
                        value: Binding(
                            get: { Double(session.volume) },
                            set: { session.volume = Float($0) }
                        ),
                        in: 0...1
                    )
                    .frame(width: layout.size(72, player: true))
                    .controlSize(.regular)
                    .help(PlayerStrings.playerVolume)
                }
                if session.episodes.count > 1 {
                    Menu {
                        ForEach(Array(session.episodes.enumerated()), id: \.element.id) { index, episode in
                            Button {
                                session.switchTo(index: index)
                            } label: {
                                if index == session.currentIndex {
                                    Label(episode.name, systemImage: "checkmark")
                                } else {
                                    Text(episode.name)
                                }
                            }
                        }
                    } label: {
                        Label(PlayerStrings.playerEpisodes, systemImage: "list.bullet")
                            .font(.system(size: layout.font(.body, player: true), weight: .medium))
                            .padding(.horizontal, layout.padding(8, player: true))
                            .frame(height: layout.size(32, player: true))
                            .background(Color.white.opacity(0.08), in: Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                Menu {
                    ForEach([0.75, 1.0, 1.25, 1.5, 2.0] as [Float], id: \.self) { value in
                        Button {
                            session.speed = value
                        } label: {
                            if abs(session.speed - value) < 0.01 {
                                Label(speedLabel(value), systemImage: "checkmark")
                            } else {
                                Text(speedLabel(value))
                            }
                        }
                    }
                } label: {
                    Text(speedLabel(session.speed))
                        .font(.system(size: layout.font(.body, player: true), weight: .medium))
                        .padding(.horizontal, layout.padding(10, player: true))
                        .frame(height: layout.size(32, player: true))
                        .background(Color.white.opacity(0.08), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Button {
                    session.togglePictureInPicture()
                } label: {
                    Image(systemName: session.isPictureInPictureActive ? "pip.exit" : "pip.enter")
                        .font(.system(size: layout.iconSize(player: true), weight: .medium))
                        .frame(width: layout.size(34, player: true), height: layout.size(34, player: true))
                        .background(Color.white.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(session.isPictureInPictureActive ? PlayerStrings.playerExitPictureInPicture : PlayerStrings.playerPictureInPicture)
                Button {
                    if let window = NSApp.keyWindow ?? NSApp.mainWindow {
                        window.toggleFullScreen(nil)
                    }
                } label: {
                    Image(systemName: session.isFullscreen
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: layout.size(16, player: true), weight: .medium))
                        .frame(width: layout.size(34, player: true), height: layout.size(34, player: true))
                        .background(Color.white.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(session.isFullscreen ? PlayerStrings.playerExitFullscreen : PlayerStrings.playerFullscreen)
                Button {
                    session.onClose?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: layout.size(16, player: true), weight: .semibold))
                        .frame(width: layout.size(34, player: true), height: layout.size(34, player: true))
                        .background(Color.white.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(PlayerStrings.playerClose)
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
        .padding(.horizontal, layout.padding(12, player: true))
        .padding(.vertical, layout.padding(10, player: true))
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(Double(min(max(PlayerEvents.overlayAlpha, 0.35), 1))))
    }

    private var waitingOverlay: some View {
        VStack(spacing: layout.spacing(12, player: true)) {
            if case .paused = session.downloadStatus {
                Image(systemName: "pause.circle")
                    .font(.system(size: layout.size(34, player: true)))
                Text(PlayerStrings.playerStatusPaused)
                    .font(.system(size: layout.font(.headline, player: true), weight: .semibold))
                Button(PlayerStrings.playerResumeDownload) {
                    session.resumeCurrentDownload()
                }
                .font(.system(size: layout.font(.body, player: true)))
                .buttonStyle(.borderedProminent)
            } else {
                ProgressView()
                    .controlSize(.large)
                Text(statusText ?? PlayerStrings.playerStatusPreparing)
                    .font(.system(size: layout.font(.headline, player: true), weight: .semibold))
                if case .downloading(let percent, _) = session.downloadStatus {
                    ProgressView(value: Double(max(0, min(percent, 1))))
                        .frame(width: layout.size(180, player: true))
                }
            }
        }
        .padding(layout.padding(24, player: true))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: layout.radius(12, player: true)))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: layout.spacing(8, player: true)) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: layout.size(32, player: true)))
            Text(message)
                .font(.system(size: layout.font(.body, player: true)))
                .multilineTextAlignment(.center)
            Button(PlayerStrings.playerRetry) {
                session.retryCurrent()
            }
            .font(.system(size: layout.font(.body, player: true)))
            .buttonStyle(.borderedProminent)
        }
        .padding(layout.padding(24, player: true))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: layout.radius(12, player: true)))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 播放会话宿主：宿主应用观察 `session` 并在主窗口内展示 `PlayerView`，不打开新窗口。
@MainActor
public final class PlayerHost: ObservableObject {
    public static let shared = PlayerHost()

    @Published public var session: PlayerSession?

    private init() {}

    public func present(_ session: PlayerSession) {
        close(captureLastFrame: false)
        self.session = session
        session.onClose = { [weak self] in
            self?.close()
        }
    }

    public func close(captureLastFrame: Bool = true) {
        guard let session else { return }
        if captureLastFrame {
            session.captureLastFrame()
        }
        self.session = nil
        session.stop()
    }
}

public enum PlayerLauncher {
    @MainActor
    public static func launch(
        url: String,
        title: String,
        episodeName: String,
        historyKey: String,
        episodeKey: String,
        referer: String,
        startMs: Int64,
        episodes: [PlayerEpisode] = [],
        titleAlpha: Float = 0.82
    ) {
        PlayerEvents.overlayAlpha = titleAlpha
        let session = PlayerSession(
            url: url,
            title: title,
            episodeName: episodeName,
            historyKey: historyKey,
            episodeKey: episodeKey,
            referer: referer,
            startMs: startMs,
            episodes: episodes
        )
        PlayerHost.shared.present(session)
    }

    @MainActor
    public static func close() {
        PlayerHost.shared.close()
    }

}
