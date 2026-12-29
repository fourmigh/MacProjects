import SwiftUI
import AppKit
import GestureKit

struct MenuBarView: View {
    @ObservedObject var state: AppState

    var body: some View {
        Toggle(L("menu.enabled", "启用触控板手势"), isOn: $state.isEnabled)
        Divider()

        Text(L("menu.gesturesHeader", "手势"))
        ForEach(GestureFeature.allCases) { feature in
            Toggle(feature.title(), isOn: Binding(
                get: { state.isFeatureEnabled(feature) },
                set: { state.setFeatureEnabled(feature, $0) }
            ))
            .disabled(!state.isEnabled)
            Text(feature.hint())
        }

        Divider()

        permissionItem(
            title: L("permission.inputMonitoring", "输入监控"),
            granted: state.permissions.inputMonitoringGranted,
            action: { state.requestInputMonitoring() }
        )
        permissionItem(
            title: L("permission.accessibility", "辅助功能"),
            granted: state.permissions.accessibilityGranted,
            action: { state.requestAccessibility() }
        )
        Button(L("menu.permissionGuide", "权限引导…")) {
            state.showOnboarding()
        }

        Divider()

        Button(L("menu.quit", "退出触控板手势")) {
            NSApp.terminate(nil)
        }
    }

    @ViewBuilder
    private func permissionItem(title: String, granted: Bool, action: @escaping () -> Void) -> some View {
        if granted {
            Text(LF("permission.status.granted", "%1$@：已授权", title))
        } else {
            Button(LF("permission.status.openSettings", "%1$@：未授权，去开启…", title), action: action)
        }
    }
}
