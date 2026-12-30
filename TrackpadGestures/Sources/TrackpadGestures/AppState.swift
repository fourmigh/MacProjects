import AppKit
import GestureKit

/// 可通过全局触控板手势触发的功能。
/// 以后新增手势：在这里加一个 case，补充标题/提示文案 key、事件类型、触发修饰键、阈值与动作即可；
/// 菜单栏会根据 `allCases` 自动生成开关项。
enum GestureFeature: String, CaseIterable, Identifiable {
    case fullScreenToggle
    case minimizeWindow
    case closeWindow

    enum InputKind {
        case magnify
        case scroll
    }

    var id: String { rawValue }

    var inputKind: InputKind {
        switch self {
        case .fullScreenToggle: return .magnify
        case .minimizeWindow, .closeWindow: return .scroll
        }
    }

    var titleKey: String {
        switch self {
        case .fullScreenToggle: return "gesture.fullscreen.title"
        case .minimizeWindow: return "gesture.minimize.title"
        case .closeWindow: return "gesture.close.title"
        }
    }

    var titleFallback: String {
        switch self {
        case .fullScreenToggle: return "全屏切换（按住 ⌃）"
        case .minimizeWindow: return "最小化窗口（按住 ⌃）"
        case .closeWindow: return "关闭窗口（按住 ⌃）"
        }
    }

    var hintKey: String {
        switch self {
        case .fullScreenToggle: return "gesture.fullscreen.hint"
        case .minimizeWindow: return "gesture.minimize.hint"
        case .closeWindow: return "gesture.close.hint"
        }
    }

    var hintFallback: String {
        switch self {
        case .fullScreenToggle: return "按住 Control 双指张开进入全屏，捏合退出全屏"
        case .minimizeWindow: return "按住 Control 双指向下滑动最小化当前窗口"
        case .closeWindow: return "按住 Control 双指向上滑动关闭当前窗口"
        }
    }

    /// 触发该功能需要按住的修饰键。
    var requiredModifiers: NSEvent.ModifierFlags {
        switch self {
        case .fullScreenToggle, .minimizeWindow, .closeWindow: return .control
        }
    }

    /// 累计阈值（magnify 为缩放量，scroll 为滚动位移）。
    var threshold: CGFloat {
        switch self {
        case .fullScreenToggle: return 0.20
        case .minimizeWindow, .closeWindow: return 120
        }
    }

    func title() -> String { L(titleKey, titleFallback) }
    func hint() -> String { L(hintKey, hintFallback) }

    func matches(modifiers: NSEvent.ModifierFlags) -> Bool {
        guard !requiredModifiers.isEmpty else { return true }
        return modifiers.contains(requiredModifiers)
    }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published private(set) var enabledFeatures: [String: Bool]
    @Published private(set) var permissions: GesturePermissionStatus

    private static let featureKeyPrefix = "trackpadGestures.feature."
    private static let debounceInterval: TimeInterval = 0.6

    private let monitor = GlobalTrackpadMonitor()
    private let fullScreenController = FrontmostFullScreenController()
    private let windowController = FrontmostWindowController()
    private var menuBarController: MenuBarController?
    private var onboardingController: OnboardingWindowController?
    private var refreshTimer: Timer?
    private var started = false

    // 捏合/张开手势状态
    private var gestureFeature: GestureFeature?
    private var accumulated: CGFloat = 0
    private var gestureTriggered = false
    private var resetWorkItem: DispatchWorkItem?
    private var lastTriggerTime: TimeInterval = 0

    // 双指滑动手势状态
    private var scrollFeature: GestureFeature?
    private var scrollPending = false
    private var scrollAccumulated: CGFloat = 0
    private var scrollTriggered = false
    private var scrollResetWorkItem: DispatchWorkItem?
    private var scrollLastTriggerTime: TimeInterval = 0

    private init() {
        let defaults = UserDefaults.standard
        var features: [String: Bool] = [:]
        for feature in GestureFeature.allCases {
            let key = Self.featureKeyPrefix + feature.rawValue
            features[feature.rawValue] = defaults.object(forKey: key) == nil
                ? true
                : defaults.bool(forKey: key)
        }
        enabledFeatures = features
        permissions = GesturePermissions.currentStatus()
    }

    // MARK: - 生命周期

    func start() {
        guard !started else { return }
        started = true
        refreshPermissions()
        menuBarController = MenuBarController(state: self)
        monitor.onMagnify = { [weak self] event in
            self?.handleMagnify(event) ?? false
        }
        monitor.onScroll = { [weak self] event in
            self?.handleScroll(event) ?? false
        }
        monitor.install()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPermissions()
                if let self, self.permissions.allGranted, !self.monitor.isInstalled {
                    self.monitor.install()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
        // 每次手动打开应用都显示引导/控制窗口，避免菜单栏图标拥挤时找不到入口
        showOnboarding()
    }

    // MARK: - 功能开关

    func isFeatureEnabled(_ feature: GestureFeature) -> Bool {
        enabledFeatures[feature.rawValue] ?? true
    }

    func setFeatureEnabled(_ feature: GestureFeature, _ enabled: Bool) {
        enabledFeatures[feature.rawValue] = enabled
        UserDefaults.standard.set(enabled, forKey: Self.featureKeyPrefix + feature.rawValue)
        if !enabled {
            if gestureFeature == feature {
                resetGesture()
            }
            if scrollFeature == feature || (feature.inputKind == .scroll && !hasAnyEnabledScrollFeature) {
                resetScrollGesture()
            }
        }
    }

    private var hasAnyEnabledScrollFeature: Bool {
        GestureFeature.allCases.contains { $0.inputKind == .scroll && isFeatureEnabled($0) }
    }

    // MARK: - 权限

    func refreshPermissions() {
        let newStatus = GesturePermissions.currentStatus()
        guard newStatus != permissions else { return }
        let wasInputGranted = permissions.inputMonitoringGranted
        let wasAccessibilityGranted = permissions.accessibilityGranted
        permissions = newStatus
        if (!wasInputGranted && newStatus.inputMonitoringGranted) ||
            (!wasAccessibilityGranted && newStatus.accessibilityGranted) {
            // 授权后重新安装全局事件监听，尽量立即生效（部分系统仍需重启应用）
            monitor.reinstall()
        }
    }

    func requestInputMonitoring() {
        GesturePermissions.requestInputMonitoringPrompt()
        GesturePermissions.openInputMonitoringSettings()
        refreshPermissions()
    }

    func requestAccessibility() {
        GesturePermissions.requestAccessibilityPrompt()
        GesturePermissions.openAccessibilitySettings()
        refreshPermissions()
    }

    func showOnboarding() {
        refreshPermissions()
        let controller = onboardingController ?? OnboardingWindowController(state: self)
        onboardingController = controller
        controller.show()
        NSApp.activate(ignoringOtherApps: true)
    }

    func closeOnboarding() {
        onboardingController?.close()
    }

    // MARK: - 全局手势处理

    private func activeFeature(
        for modifiers: NSEvent.ModifierFlags,
        kind: GestureFeature.InputKind
    ) -> GestureFeature? {
        GestureFeature.allCases.first { feature in
            feature.inputKind == kind && isFeatureEnabled(feature) && feature.matches(modifiers: modifiers)
        }
    }

    /// 返回 true 表示吞掉该手势事件，避免前台应用（如浏览器）同时缩放。
    private func handleMagnify(_ event: TrackpadMagnifyEvent) -> Bool {
        guard let feature = activeFeature(for: event.modifierFlags, kind: .magnify) else {
            resetGesture()
            return false
        }
        if gestureFeature != feature {
            cancelReset()
            accumulated = 0
            gestureTriggered = false
            gestureFeature = feature
        }
        let phase = event.phase
        if phase == .began {
            cancelReset()
            accumulated = 0
            gestureTriggered = false
        }
        if phase == .ended || phase == .cancelled {
            resetGesture()
            return true
        }
        if !gestureTriggered {
            accumulated += event.magnification
            if abs(accumulated) >= feature.threshold {
                gestureTriggered = true
                let spreading = accumulated > 0
                // 异步执行全屏操作，避免阻塞事件 tap 回调导致超时
                Task { @MainActor [weak self] in
                    self?.trigger(feature, spreading: spreading)
                }
            }
        }
        if phase.isEmpty {
            cancelReset()
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor in self?.resetGesture() }
            }
            resetWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
        }
        return true
    }

    /// 返回 true 表示吞掉该滚动事件，避免前台应用同时滚动。
    private func handleScroll(_ event: TrackpadScrollEvent) -> Bool {
        guard event.hasPreciseScrollingDeltas,
              event.modifierFlags.contains(.control),
              hasAnyEnabledScrollFeature else {
            resetScrollGesture()
            return false
        }
        // 惯性滚动阶段也吞掉，避免窗口操作后前台应用继续滚动
        if !event.momentumPhase.isEmpty {
            return true
        }
        let phase = event.phase
        if phase == .ended || phase == .cancelled {
            let wasActive = scrollPending || scrollFeature != nil
            resetScrollGesture()
            return wasActive
        }
        if phase == .began || (!scrollPending && scrollFeature == nil) {
            cancelScrollReset()
            scrollAccumulated = 0
            scrollTriggered = false
            scrollFeature = nil
            scrollPending = true
        }
        if scrollFeature == nil {
            guard abs(event.deltaY) > 0.01 else {
                return scrollPending
            }
            // 物理方向：手指向下（deltaY < 0）最小化，向上（deltaY > 0）关闭
            let candidate: GestureFeature = event.deltaY < 0 ? .minimizeWindow : .closeWindow
            guard isFeatureEnabled(candidate) else {
                resetScrollGesture()
                return false
            }
            scrollFeature = candidate
            scrollAccumulated = 0
            scrollTriggered = false
        }
        guard let feature = scrollFeature else { return scrollPending }
        let deltaForFeature = feature == .minimizeWindow ? -event.deltaY : event.deltaY
        if deltaForFeature > 0 && !scrollTriggered {
            scrollAccumulated += deltaForFeature
            if scrollAccumulated >= feature.threshold {
                scrollTriggered = true
                let featureToTrigger = feature
                Task { @MainActor [weak self] in
                    self?.triggerScroll(featureToTrigger)
                }
            }
        }
        if phase.isEmpty {
            cancelScrollReset()
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor in self?.resetScrollGesture() }
            }
            scrollResetWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
        }
        return true
    }

    private func trigger(_ feature: GestureFeature, spreading: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastTriggerTime >= Self.debounceInterval else { return }
        lastTriggerTime = now
        switch feature {
        case .fullScreenToggle:
            // 张开进入全屏，捏合退出全屏
            fullScreenController.setFrontmostWindowFullScreen(spreading)
        case .minimizeWindow, .closeWindow:
            break
        }
    }

    private func triggerScroll(_ feature: GestureFeature) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - scrollLastTriggerTime >= Self.debounceInterval else { return }
        scrollLastTriggerTime = now
        switch feature {
        case .minimizeWindow:
            windowController.minimizeFrontmostWindow()
        case .closeWindow:
            windowController.closeFrontmostWindow()
        case .fullScreenToggle:
            break
        }
    }

    private func resetGesture() {
        cancelReset()
        accumulated = 0
        gestureTriggered = false
        gestureFeature = nil
    }

    private func cancelReset() {
        resetWorkItem?.cancel()
        resetWorkItem = nil
    }

    private func resetScrollGesture() {
        cancelScrollReset()
        scrollPending = false
        scrollAccumulated = 0
        scrollTriggered = false
        scrollFeature = nil
    }

    private func cancelScrollReset() {
        scrollResetWorkItem?.cancel()
        scrollResetWorkItem = nil
    }
}
