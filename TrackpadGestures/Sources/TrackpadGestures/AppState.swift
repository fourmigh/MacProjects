import AppKit
import GestureKit

/// 可通过全局触控板手势触发的功能。
/// 以后新增手势：在这里加一个 case，补充标题/提示文案 key、触发修饰键、阈值与方向动作即可；
/// 菜单栏会根据 `allCases` 自动生成开关项。
enum GestureFeature: String, CaseIterable, Identifiable {
    case fullScreenToggle

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .fullScreenToggle: return "gesture.fullscreen.title"
        }
    }

    var titleFallback: String {
        switch self {
        case .fullScreenToggle: return "全屏切换（按住 ⌃）"
        }
    }

    var hintKey: String {
        switch self {
        case .fullScreenToggle: return "gesture.fullscreen.hint"
        }
    }

    var hintFallback: String {
        switch self {
        case .fullScreenToggle: return "按住 Control 双指张开进入全屏，捏合退出全屏"
        }
    }

    /// 触发该功能需要按住的修饰键。
    var requiredModifiers: NSEvent.ModifierFlags {
        switch self {
        case .fullScreenToggle: return .control
        }
    }

    /// 累计捏合量阈值（绝对值）。
    var threshold: CGFloat {
        switch self {
        case .fullScreenToggle: return 0.20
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

    @Published var isEnabled: Bool {
        didSet {
            guard oldValue != isEnabled else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { resetGesture() }
        }
    }

    @Published private(set) var enabledFeatures: [String: Bool]
    @Published private(set) var permissions: GesturePermissionStatus

    private static let enabledKey = "trackpadGestures.enabled"
    private static let featureKeyPrefix = "trackpadGestures.feature."
    private static let debounceInterval: TimeInterval = 0.6

    private let monitor = GlobalTrackpadMonitor()
    private let fullScreenController = FrontmostFullScreenController()
    private var onboardingController: OnboardingWindowController?
    private var refreshTimer: Timer?
    private var started = false

    private var gestureFeature: GestureFeature?
    private var accumulated: CGFloat = 0
    private var gestureTriggered = false
    private var resetWorkItem: DispatchWorkItem?
    private var lastTriggerTime: TimeInterval = 0

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.enabledKey) == nil {
            isEnabled = true
        } else {
            isEnabled = defaults.bool(forKey: Self.enabledKey)
        }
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
        monitor.onMagnify = { [weak self] event in
            self?.handleMagnify(event)
        }
        monitor.install()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshPermissions() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
        if !permissions.allGranted {
            showOnboarding()
        }
    }

    // MARK: - 功能开关

    func isFeatureEnabled(_ feature: GestureFeature) -> Bool {
        enabledFeatures[feature.rawValue] ?? true
    }

    func setFeatureEnabled(_ feature: GestureFeature, _ enabled: Bool) {
        enabledFeatures[feature.rawValue] = enabled
        UserDefaults.standard.set(enabled, forKey: Self.featureKeyPrefix + feature.rawValue)
        if !enabled && gestureFeature == feature {
            resetGesture()
        }
    }

    // MARK: - 权限

    func refreshPermissions() {
        let newStatus = GesturePermissions.currentStatus()
        guard newStatus != permissions else { return }
        let wasInputGranted = permissions.inputMonitoringGranted
        permissions = newStatus
        if !wasInputGranted && newStatus.inputMonitoringGranted {
            // 输入监控授权后重新安装监听，尽量立即生效（部分系统仍需重启应用）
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

    private func activeFeature(for modifiers: NSEvent.ModifierFlags) -> GestureFeature? {
        GestureFeature.allCases.first { feature in
            isFeatureEnabled(feature) && feature.matches(modifiers: modifiers)
        }
    }

    private func handleMagnify(_ event: TrackpadMagnifyEvent) {
        guard isEnabled else { return }
        guard let feature = activeFeature(for: event.modifierFlags) else {
            resetGesture()
            return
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
            return
        }
        if !gestureTriggered {
            accumulated += event.magnification
            if abs(accumulated) >= feature.threshold {
                gestureTriggered = true
                trigger(feature, spreading: accumulated > 0)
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
    }

    private func trigger(_ feature: GestureFeature, spreading: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastTriggerTime >= Self.debounceInterval else { return }
        lastTriggerTime = now
        switch feature {
        case .fullScreenToggle:
            // 张开进入全屏，捏合退出全屏
            fullScreenController.setFrontmostWindowFullScreen(spreading)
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
}
