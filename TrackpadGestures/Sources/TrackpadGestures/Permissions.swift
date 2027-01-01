import AppKit
import SwiftUI
import GestureKit

/// 首次启动的权限引导窗口（输入监控 + 辅助功能），带示意图步骤。
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let state: AppState
    private var hasSizedWindow = false

    init(state: AppState) {
        self.state = state
        super.init()
    }

    var isVisible: Bool {
        window?.isVisible == true
    }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: OnboardingView(state: state) { [weak self] height in
                self?.updateContentHeight(height)
            })
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable]
            window.title = L("onboarding.windowTitle", "触控板手势权限引导")
            window.isReleasedWhenClosed = false
            window.delegate = self
            let initialHeight: CGFloat = state.permissions.allGranted ? 340 : 760
            position(window, contentHeight: initialHeight, animate: false)
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func hide() {
        window?.orderOut(nil)
    }

    /// 关闭窗口仅隐藏，保留窗口实例与内容状态，应用继续常驻菜单栏。
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    /// 根据内容高度自适应窗口高度，并限制在屏幕可用范围内（超出时由内部 ScrollView 滚动）。
    private func updateContentHeight(_ contentHeight: CGFloat) {
        guard let window else { return }
        let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let chromeHeight = window.frame.height - window.contentRect(forFrameRect: window.frame).height
        let maxContentHeight = max(300, screenFrame.height - 80 - chromeHeight)
        let targetHeight = min(max(contentHeight, 140), maxContentHeight)
        position(window, contentHeight: targetHeight, animate: hasSizedWindow)
        hasSizedWindow = true
    }

    private func position(_ window: NSWindow, contentHeight: CGFloat, animate: Bool) {
        let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let chromeHeight = window.frame.height - window.contentRect(forFrameRect: window.frame).height
        let frameHeight = contentHeight + chromeHeight
        let width: CGFloat = 620
        let target = NSRect(
            x: round(screenFrame.midX - width / 2),
            y: round(screenFrame.maxY - 36 - frameHeight),
            width: width,
            height: frameHeight
        )
        window.setFrame(target, display: true, animate: animate)
    }
}

private struct OnboardingContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct OnboardingView: View {
    @ObservedObject var state: AppState
    let onContentHeightChange: @MainActor (CGFloat) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header

                PermissionGuideCard(
                    step: 1,
                    title: L("permission.inputMonitoring", "输入监控"),
                    detail: L("onboarding.inputMonitoring.detail", "用于在任意应用中监听触控板手势。"),
                    steps: L(
                        "onboarding.steps.inputMonitoring",
                        "① 点击下方按钮打开系统设置\n② 在「隐私与安全性 → 输入监控」列表找到「触控板手势」\n③ 打开右侧开关；若未生效，请退出并重新打开应用"
                    ),
                    imagePath: L("tutorial.inputMonitoring.image", "Tutorial/zh-Hans/input-monitoring.png"),
                    caption: L(
                        "onboarding.image.caption.inputMonitoring",
                        "示意图：在「输入监控」中打开「触控板手势」开关"
                    ),
                    granted: state.permissions.inputMonitoringGranted,
                    actionTitle: L("onboarding.action.openInputMonitoring", "打开输入监控设置…"),
                    action: { state.requestInputMonitoring() }
                )

                PermissionGuideCard(
                    step: 2,
                    title: L("permission.accessibility", "辅助功能"),
                    detail: L("onboarding.accessibility.detail", "用于切换最前台应用窗口全屏，并在不支持时发送 ⌃⌘F。"),
                    steps: L(
                        "onboarding.steps.accessibility",
                        "① 点击下方按钮打开系统设置\n② 在「隐私与安全性 → 辅助功能」列表找到「触控板手势」\n③ 打开右侧开关；回到本窗口会自动刷新"
                    ),
                    imagePath: L("tutorial.accessibility.image", "Tutorial/zh-Hans/accessibility.png"),
                    caption: L(
                        "onboarding.image.caption.accessibility",
                        "示意图：在「辅助功能」中打开「触控板手势」开关"
                    ),
                    granted: state.permissions.accessibilityGranted,
                    actionTitle: L("onboarding.action.openAccessibility", "打开辅助功能设置…"),
                    action: { state.requestAccessibility() }
                )

                Divider()

                footer
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: OnboardingContentHeightKey.self,
                        value: proxy.size.height
                    )
                }
            )
        }
        .frame(width: 620)
        .onPreferenceChange(OnboardingContentHeightKey.self) { height in
            guard height > 0 else { return }
            let callback = onContentHeightChange
            Task { @MainActor in
                callback(height)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("onboarding.title", "授予权限以启用全局手势"))
                .font(.title2.bold())
            Text(L(
                "onboarding.detail",
                "触控板手势工具需要「输入监控」来全局监听触控板手势，需要「辅助功能」来切换最前台应用窗口的全屏状态。"
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if state.permissions.allGranted {
                VStack(alignment: .leading, spacing: 8) {
                    Label(L("onboarding.allGranted", "权限已全部授予，可以开始使用。"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(L("onboarding.gestures.header", "按住 Control ⌃ 使用以下手势："))
                        .font(.callout)
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                        GestureHintRow(
                            label: L("onboarding.gesture.fullscreen.label", "① 全屏切换："),
                            text: L("onboarding.gesture.fullscreen.text", "双指张开进入全屏，捏合退出全屏")
                        )
                        GestureHintRow(
                            label: L("onboarding.gesture.minimize.label", "② 最小化窗口："),
                            text: L("onboarding.gesture.minimize.text", "双指向下滑动")
                        )
                        GestureHintRow(
                            label: L("onboarding.gesture.close.label", "③ 关闭窗口："),
                            text: L("onboarding.gesture.close.text", "双指向上滑动")
                        )
                    }
                    .font(.callout)
                    Text(L(
                        "onboarding.allGrantedHint",
                        "按住 Control 时手势由本工具接管，前台应用不会同时缩放或滚动。应用常驻菜单栏（双箭头图标），左键点击可显示或隐藏本窗口，右键可打开手势菜单；再次打开应用也可回到本窗口。"
                    ))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(L(
                    "onboarding.restartHint",
                    "在系统设置中开启后回到这里会自动刷新；若输入监控未生效，请退出并重新打开应用。"
                ))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button(L("onboarding.action.recheck", "重新检查")) {
                    state.refreshPermissions()
                }
                Spacer()
                Button(state.permissions.allGranted
                    ? L("onboarding.action.done", "完成")
                    : L("onboarding.action.close", "关闭")) {
                    state.closeOnboarding()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

private struct GestureHintRow: View {
    let label: String
    let text: String

    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label)
                .gridColumnAlignment(.leading)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PermissionGuideCard: View {
    let step: Int
    let title: String
    let detail: String
    let steps: String
    let imagePath: String
    let caption: String
    let granted: Bool
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle().fill(granted ? Color.green : Color.accentColor)
                    Text("\(step)")
                        .font(.headline)
                        .foregroundStyle(.white)
                }
                .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if granted {
                    Label(L("permission.granted", "已授权"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.callout)
                } else {
                    Button(actionTitle, action: action)
                }
            }

            if !granted {
                Text(steps)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if let image = tutorialImage {
                    VStack(alignment: .leading, spacing: 4) {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.secondary.opacity(0.25))
                            )
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.25))
        )
    }

    private var tutorialImage: NSImage? {
        let url = L10n.resourcesDirectory.appendingPathComponent(imagePath)
        return NSImage(contentsOf: url)
    }
}
