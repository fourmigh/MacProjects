import AppKit
import SwiftUI
import GestureKit

/// 首次启动的权限引导窗口（输入监控 + 辅助功能）。
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let state: AppState

    init(state: AppState) {
        self.state = state
        super.init()
    }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: OnboardingView(state: state))
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable]
            window.title = L("onboarding.windowTitle", "触控板手势权限引导")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(hosting.view.fittingSize)
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

struct OnboardingView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("onboarding.title", "授予权限以启用全局手势"))
                .font(.title2.bold())
            Text(L(
                "onboarding.detail",
                "触控板手势工具需要「输入监控」来全局监听触控板手势，需要「辅助功能」来切换最前台应用窗口的全屏状态。"
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            PermissionRow(
                title: L("permission.inputMonitoring", "输入监控"),
                detail: L("onboarding.inputMonitoring.detail", "用于在任意应用中监听触控板手势。"),
                granted: state.permissions.inputMonitoringGranted,
                actionTitle: L("onboarding.action.openInputMonitoring", "打开输入监控设置…"),
                action: { state.requestInputMonitoring() }
            )
            PermissionRow(
                title: L("permission.accessibility", "辅助功能"),
                detail: L("onboarding.accessibility.detail", "用于切换最前台应用窗口全屏，并在不支持时发送 ⌃⌘F。"),
                granted: state.permissions.accessibilityGranted,
                actionTitle: L("onboarding.action.openAccessibility", "打开辅助功能设置…"),
                action: { state.requestAccessibility() }
            )

            Divider()

            if state.permissions.allGranted {
                Label(L("onboarding.allGranted", "权限已全部授予，可以开始使用。"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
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
        .padding(24)
        .frame(width: 460)
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? .green : .orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if granted {
                Text(L("permission.granted", "已授权"))
                    .foregroundStyle(.green)
                    .font(.callout)
            } else {
                Button(actionTitle, action: action)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.25))
        )
    }
}
