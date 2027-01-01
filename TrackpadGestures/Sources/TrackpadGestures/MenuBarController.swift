import AppKit

/// 菜单栏状态项与下拉菜单（AppKit NSStatusItem，常驻菜单栏）。
/// 左键点击显示/隐藏权限引导窗口，右键（或 Control+点击）弹出功能菜单。
@MainActor
final class MenuBarController: NSObject {
    private let state: AppState
    private let statusItem: NSStatusItem
    private let menu = NSMenu()

    init(state: AppState) {
        self.state = state
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        configureStatusItem()
        menu.autoenablesItems = false
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        let description = L("app.menuTitle", "触控板手势")
        let image = NSImage(
            systemSymbolName: "arrow.up.left.and.arrow.down.right",
            accessibilityDescription: description
        )
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageOnly
        button.toolTip = description
        button.setAccessibilityLabel(description)
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            state.toggleOnboarding()
        }
    }

    private func showMenu() {
        state.refreshPermissions()
        rebuildMenu()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        menu.addItem(disabledItem(L("menu.gesturesHeader", "手势")))
        for feature in GestureFeature.allCases {
            let item = NSMenuItem(
                title: feature.title(),
                action: #selector(toggleFeature(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = feature.rawValue
            item.state = state.isFeatureEnabled(feature) ? .on : .off
            item.isEnabled = true
            menu.addItem(item)

            let hint = NSMenuItem(title: feature.hint(), action: nil, keyEquivalent: "")
            hint.isEnabled = false
            menu.addItem(hint)
        }

        menu.addItem(.separator())

        addPermissionItem(
            title: L("permission.inputMonitoring", "输入监控"),
            granted: state.permissions.inputMonitoringGranted,
            action: #selector(openInputMonitoring)
        )
        addPermissionItem(
            title: L("permission.accessibility", "辅助功能"),
            granted: state.permissions.accessibilityGranted,
            action: #selector(openAccessibility)
        )

        let guide = NSMenuItem(
            title: L("menu.permissionGuide", "权限引导…"),
            action: #selector(showOnboarding),
            keyEquivalent: ""
        )
        guide.target = self
        guide.isEnabled = true
        menu.addItem(guide)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: L("menu.quit", "退出触控板手势"),
            action: #selector(quit),
            keyEquivalent: ""
        )
        quit.target = self
        quit.isEnabled = true
        menu.addItem(quit)
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func addPermissionItem(title: String, granted: Bool, action: Selector) {
        if granted {
            menu.addItem(disabledItem(LF("permission.status.granted", "%1$@：已授权", title)))
        } else {
            let item = NSMenuItem(
                title: LF("permission.status.openSettings", "%1$@：未授权，去开启…", title),
                action: action,
                keyEquivalent: ""
            )
            item.target = self
            item.isEnabled = true
            menu.addItem(item)
        }
    }

    // MARK: - Actions

    @objc private func toggleFeature(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let feature = GestureFeature(rawValue: raw) else { return }
        state.setFeatureEnabled(feature, !state.isFeatureEnabled(feature))
    }

    @objc private func openInputMonitoring() {
        state.requestInputMonitoring()
    }

    @objc private func openAccessibility() {
        state.requestAccessibility()
    }

    @objc private func showOnboarding() {
        state.showOnboarding()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
