import AppKit
import GestureKit

/// 可通过全局触控板手势触发的功能（菜单开关与文案）。
/// 手势识别与动作执行由 GestureKit 的 `WindowGestureEngine` 提供，
/// 这里只负责菜单开关、Control 修饰键与全局事件转发。
enum GestureFeature: String, CaseIterable, Identifiable {
    case fullScreenToggle
    case minimizeWindow
    case closeWindow

    var id: String { rawValue }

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

    func title() -> String { L(titleKey, titleFallback) }
    func hint() -> String { L(hintKey, hintFallback) }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published private(set) var enabledFeatures: [String: Bool]
    @Published private(set) var permissions: GesturePermissionStatus

    private static let featureKeyPrefix = "trackpadGestures.feature."

    private let monitor = GlobalTrackpadMonitor()
    private let gestureEngine = WindowGestureEngine()
    private var menuBarController: MenuBarController?
    private var onboardingController: OnboardingWindowController?
    private var refreshTimer: Timer?
    private var started = false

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
        gestureEngine.isActionEnabled = { [weak self] action in
            self?.isGestureActionEnabled(action) ?? false
        }
        gestureEngine.onAction = { action in
            // 仅记录日志；返回 false 表示继续执行默认目标动作。
            NSLog("TrackpadGestures action: \(action)")
            return false
        }
        monitor.onMagnify = { [weak self] event in
            guard let self else { return false }
            guard event.modifierFlags.contains(.control) else {
                self.gestureEngine.reset()
                return false
            }
            return self.gestureEngine.handleMagnify(event)
        }
        monitor.onScroll = { [weak self] event in
            guard let self else { return false }
            guard event.modifierFlags.contains(.control) else {
                self.gestureEngine.reset()
                return false
            }
            return self.gestureEngine.handleScroll(event)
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
            gestureEngine.reset()
        }
    }

    private func isGestureActionEnabled(_ action: WindowGestureAction) -> Bool {
        switch action {
        case .enterFullScreen, .exitFullScreen:
            return isFeatureEnabled(.fullScreenToggle)
        case .minimizeWindow:
            return isFeatureEnabled(.minimizeWindow)
        case .closeWindow:
            return isFeatureEnabled(.closeWindow)
        }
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
}
