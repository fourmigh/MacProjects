import AppKit
import SwiftUI
import PlayerKit
import LayoutKit

@MainActor
final class MineModel: ObservableObject {
    static let shared = MineModel()

    @Published var section = 0
    @Published var baseUrlInput = ""
    @Published var videoCacheSize: Int64 = 0
    @Published var confirmClearVideo = false
    @Published var tmdbKeyInput = ""

    private init() {}

    func sync(controller: BrowserController) {
        baseUrlInput = controller.settings.baseUrl
        tmdbKeyInput = controller.settings.storedTmdbApiKey
    }

    func refreshCache() {
        videoCacheSize = VideoDownloadManager.shared.cacheSize()
    }
}

private let sectionTitles: [(key: String, fallback: String)] = [
    ("mine.section.history", "观看历史"),
    ("mine.section.nav", "栏目"),
    ("mine.section.settings", "设置"),
]

struct MineView: View {
    @ObservedObject var controller: BrowserController
    @ObservedObject var model = MineModel.shared
    @ObservedObject var prefs = PlayerPreferences.shared
    @ObservedObject var layout = LayoutMetrics.shared
    @ObservedObject var sync = HistorySyncService.shared
    @ObservedObject var touchpadPermission = TouchpadPermission.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: layout.spacing(6)) {
                ForEach(Array(sectionTitles.enumerated()), id: \.offset) { index, item in
                    Button {
                        model.section = index
                    } label: {
                        Text(L(item.key, item.fallback))
                            .font(.system(size: layout.font(.headline), weight: model.section == index ? .semibold : .regular))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, layout.padding(10))
                            .background(
                                RoundedRectangle(cornerRadius: layout.radius(7))
                                    .fill(model.section == index
                                        ? Color(argb: prefs.accentColor).opacity(0.22)
                                        : Color.clear)
                            )
                            .foregroundStyle(model.section == index
                                ? Color(argb: prefs.accentColor)
                                : Color.white.opacity(0.75))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, layout.padding(16))
            .padding(.vertical, layout.padding(10))
            Divider()
            Group {
                switch model.section {
                case 0:
                    historyPanel
                case 1:
                    NavPanelView(controller: controller)
                default:
                    settingsPanel
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(red: 0.07, green: 0.07, blue: 0.095))
        .onAppear {
            model.sync(controller: controller)
            model.refreshCache()
            touchpadPermission.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            touchpadPermission.refresh()
        }
        .overlay {
            if model.confirmClearVideo {
                PlayerConfirmDialog(
                    title: L("settings.clearVideo.title", "清除视频缓存"),
                    message: L("settings.clearVideo.message", "删除所有视频缓存和下载任务？"),
                    confirmTitle: L("settings.clear.action", "清除"),
                    cancelTitle: L("common.cancel", "取消"),
                    onConfirm: {
                        model.confirmClearVideo = false
                        VideoDownloadManager.shared.clearAll()
                        model.refreshCache()
                    },
                    onCancel: { model.confirmClearVideo = false }
                )
            }
        }
    }

    // MARK: - 观看历史

    private var historyPanel: some View {
        HistoryPanel(
            entries: controller.history,
            onOpen: { entry in
                let hasVideo = !entry.videoUrl.isEmpty ||
                    entry.episodes[entry.episodeKey]?.videoUrl.isEmpty == false
                if !hasVideo {
                    controller.showMine = false
                }
                controller.openHistory(entry)
            },
            onPlayInternal: { entry in
                controller.openHistoryWithMedia3(entry)
            },
            onOpenEpisode: { entry, episodeKey in
                let hasVideo = entry.episodes[episodeKey]?.videoUrl.isEmpty == false
                if !hasVideo {
                    controller.showMine = false
                }
                controller.openEpisode(entry, episodeKey: episodeKey)
            },
            onDownloadEpisode: { entry, episodeKey in
                controller.downloadEpisode(entry: entry, episodeKey: episodeKey)
            },
            onPauseDownload: { entry, episodeKey in
                if let url = entry.episodes[episodeKey]?.videoUrl, !url.isEmpty {
                    VideoDownloadManager.shared.pause(id: VideoDownloadManager.idFor(url))
                }
            },
            onResumeDownload: { entry, episodeKey in
                if let url = entry.episodes[episodeKey]?.videoUrl, !url.isEmpty {
                    VideoDownloadManager.shared.resume(id: VideoDownloadManager.idFor(url))
                }
            },
            onRemoveDownload: { entry, episodeKey in
                if let url = entry.episodes[episodeKey]?.videoUrl, !url.isEmpty {
                    VideoDownloadManager.shared.remove(id: VideoDownloadManager.idFor(url))
                }
            },
            onRemove: { entry in
                controller.removeHistory(entry.key)
            },
            onClear: {
                controller.clearHistory()
            },
            onCopyLink: { entry in
                controller.copyHistoryUrl(entry)
            }
        )
    }

    // MARK: - 设置

    private var settingsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.spacing(14)) {
                domainCard
                loadingGlassCard
                historySyncCard
                touchpadPermissionCard
                PlayerDefaultSettingView()
                PlayerGestureSettingView()
                PlayerAccentSettingView()
                tmdbCard
                videoCacheCard
                aboutCard
            }
            .padding(layout.padding(16))
        }
    }

    private var domainCard: some View {
        SettingsCard {
            Text(L("settings.domain.title", "网站域名"))
                .layoutFont(.headline)
            Text(L("settings.domain.desc", "站点换域名时在这里修改。分类路径沿用原站规则，换到不同模板的站点可能失效。"))
                .layoutFont(.caption)
                .foregroundStyle(.secondary)
            TextField("https://…", text: $model.baseUrlInput)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: layout.font(.body)))
                .frame(height: layout.controlHeight())
            HStack(spacing: layout.spacing(8)) {
                Button(L("settings.save", "保存")) {
                    guard let normalized = SettingsStore.normalize(model.baseUrlInput) else {
                        controller.toast(L("toast.invalidDomain", "域名格式不正确"))
                        return
                    }
                    model.baseUrlInput = normalized
                    controller.changeBaseUrl(normalized)
                    controller.toast(L("toast.domainChanged", "已切换域名"))
                    controller.returnToWebHome()
                }
                .layoutFont(.body)
                .frame(minHeight: layout.controlHeight())
                .buttonStyle(.borderedProminent)
                Button(L("settings.domain.reset", "恢复默认")) {
                    model.baseUrlInput = SettingsStore.defaultBaseUrl
                    controller.changeBaseUrl(SettingsStore.defaultBaseUrl)
                    controller.toast(L("toast.domainReset", "已恢复默认域名"))
                    controller.returnToWebHome()
                }
                .layoutFont(.body)
                .frame(minHeight: layout.controlHeight())
            }
        }
    }

    // MARK: - 局域网同步

    private var historySyncCard: some View {
        SettingsCard {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("settings.sync.title", "局域网同步"))
                        .layoutFont(.headline)
                    Text(L("settings.sync.desc", "同一 Wi-Fi 下与 Android 版 WebFilm 同步观看历史：两端历史合并成同一份清单。首次配对请比对两端显示的 6 位数字。"))
                        .layoutFont(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { sync.enabled },
                    set: { sync.setEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            if sync.enabled {
                if sync.running {
                    Text(LF("settings.sync.running", "服务运行中 · 端口 %1$d · 本机「%2$@」", Int(sync.port), sync.store.deviceName))
                        .layoutFont(.caption)
                        .foregroundStyle(.secondary)
                } else if sync.errorText.isEmpty {
                    Text(L("settings.sync.starting", "正在启动服务…"))
                        .layoutFont(.caption)
                        .foregroundStyle(.secondary)
                }
                if !sync.errorText.isEmpty {
                    Text(sync.errorText)
                        .layoutFont(.caption)
                        .foregroundStyle(.orange)
                }
                ForEach(sync.pending, id: \.id) { pairing in
                    VStack(alignment: .leading, spacing: layout.spacing(6)) {
                        Text(LF("settings.sync.pending", "%1$@ 请求配对，请和手机上的数字比对：", pairing.deviceName))
                            .layoutFont(.callout)
                        Text(Self.spacedSas(pairing.sas))
                            .font(.system(size: layout.font(.title), weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(argb: prefs.accentColor))
                        HStack(spacing: layout.spacing(8)) {
                            Button(L("settings.sync.approve", "数字一致，允许")) {
                                pairing.approve()
                            }
                            .layoutFont(.body)
                            .buttonStyle(.borderedProminent)
                            Button(L("settings.sync.reject", "拒绝")) {
                                pairing.reject()
                            }
                            .layoutFont(.body)
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(layout.padding(10))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: layout.radius(8)))
                }
                if sync.pairedDevices.isEmpty {
                    Text(L("settings.sync.noPaired", "还没有已配对设备：在手机版 WebFilm 的「我的 → 设置 → 观看历史同步」里找到这台 Mac 并配对。"))
                        .layoutFont(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: layout.spacing(4)) {
                        Text(L("settings.sync.paired", "已配对设备"))
                            .layoutFont(.subheadline, weight: .medium)
                        ForEach(sync.pairedDevices, id: \.deviceId) { device in
                            HStack {
                                Text(device.deviceName)
                                    .layoutFont(.callout)
                                Spacer()
                                Button(L("settings.sync.remove", "移除")) {
                                    sync.unpair(device)
                                }
                                .layoutFont(.caption)
                            }
                        }
                    }
                }
                if !sync.lastSyncText.isEmpty {
                    Text(sync.lastSyncText)
                        .layoutFont(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(LF("settings.sync.deviceName", "本机名称：%1$@（手机端会显示这个名字）", sync.store.deviceName))
                    .layoutFont(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 无线触摸板权限

    private var touchpadPermissionCard: some View {
        SettingsCard {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("settings.touchpad.title", "无线触摸板"))
                        .layoutFont(.headline)
                    Text(L("settings.touchpad.desc", "手机触摸板的「鼠标」模式需要「辅助功能」权限才能移动系统光标；播放器和窗口手势不受影响。"))
                        .layoutFont(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(
                    touchpadPermission.accessibilityTrusted
                        ? L("settings.touchpad.granted", "已授权")
                        : L("settings.touchpad.denied", "未授权")
                )
                .layoutFont(.caption)
                .foregroundStyle(touchpadPermission.accessibilityTrusted ? Color.green : Color.orange)
            }
            if touchpadPermission.accessibilityTrusted {
                Text(L("settings.touchpad.ready", "鼠标模式可用。如果光标仍不移动，请退出并重新打开 WebFilm。"))
                    .layoutFont(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(L("settings.touchpad.hint", "在「系统设置 → 隐私与安全性 → 辅助功能」里勾选 WebFilm，授权后需退出并重新打开 WebFilm。"))
                    .layoutFont(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: layout.spacing(8)) {
                    Button(L("settings.touchpad.request", "请求权限")) {
                        touchpadPermission.request()
                    }
                    .layoutFont(.body)
                    .frame(minHeight: layout.controlHeight())
                    .buttonStyle(.borderedProminent)
                    Button(L("settings.touchpad.openSettings", "打开辅助功能设置")) {
                        touchpadPermission.openSettings()
                    }
                    .layoutFont(.body)
                    .frame(minHeight: layout.controlHeight())
                }
            }
        }
    }

    private static func spacedSas(_ sas: String) -> String {
        guard sas.count == 6 else { return sas }
        let middle = sas.index(sas.startIndex, offsetBy: 3)
        return "\(sas[..<middle]) \(sas[middle...])"
    }

    private var loadingGlassCard: some View {
        SettingsCard {
            Text(L("settings.loadingGlass.title", "加载界面毛玻璃"))
                .layoutFont(.headline)
            Text(L("settings.loadingGlass.desc", "数值越小越透明，越能看清加载时后面的页面；拖动时可在下方实时预览。"))
                .layoutFont(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: layout.spacing(10)) {
                Slider(
                    value: Binding(
                        get: { Double(controller.loadingGlassOpacity) },
                        set: { value in
                            let clamped = Float(min(max(value, 0), 1))
                            controller.loadingGlassOpacity = clamped
                            controller.settings.loadingGlassOpacity = clamped
                        }
                    ),
                    in: 0...1
                )
                Text(LF("settings.loadingGlass.value", "%1$d%%", Int((controller.loadingGlassOpacity * 100).rounded())))
                    .layoutFont(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: layout.size(42), alignment: .trailing)
            }
            LoadingGlassPreview(opacity: Double(controller.loadingGlassOpacity))
        }
    }

    private var tmdbCard: some View {
        SettingsCard {
            Text(L("settings.tmdb.title", "TMDb API Key"))
                .layoutFont(.headline)
            Text(L("settings.tmdb.desc", "用于系列电影自动整合，保存在系统钥匙串（Keychain）。"))
                .layoutFont(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: layout.spacing(8)) {
                SecureField(L("settings.tmdb.placeholder", "32 位 API Key"), text: $model.tmdbKeyInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: layout.font(.body)))
                    .frame(height: layout.controlHeight())
                Button(L("settings.save", "保存")) {
                    if controller.settings.saveTmdbApiKey(model.tmdbKeyInput) {
                        model.tmdbKeyInput = controller.settings.storedTmdbApiKey
                        controller.toast(L("toast.saved", "已保存"))
                    } else {
                        controller.toast(L("toast.saveFailed", "保存失败，请检查钥匙串权限"))
                    }
                }
                .layoutFont(.body)
                .frame(minHeight: layout.controlHeight())
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var videoCacheCard: some View {
        SettingsCard {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("settings.videoCache.title", "视频缓存"))
                        .layoutFont(.headline)
                    Text(L("settings.videoCache.desc", "播放和下载共用的视频缓存，不会自动清理，需要时手动清除。"))
                        .layoutFont(.caption)
                        .foregroundStyle(.secondary)
                    Text(LF("settings.videoCache.used", "已用 %1$@", formatCacheSize(model.videoCacheSize)))
                        .layoutFont(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("settings.clear.action", "清除")) {
                    model.confirmClearVideo = true
                }
                .layoutFont(.body)
                .frame(minHeight: layout.controlHeight())
            }
        }
    }

    private var aboutCard: some View {
        SettingsCard {
            Text(L("settings.about.title", "关于"))
                .layoutFont(.headline)
            Text(L("settings.about.version", "WebFilm 1.0"))
                .layoutFont(.body)
            Text(L("settings.about.desc", "原生界面读取站点公开数据，不修改影片资源。播放和下载产生的视频缓存仅保存在本机，可在上方手动清除；视频内容由站点提供，版权归其合法持有人所有。"))
                .layoutFont(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func formatCacheSize(_ bytes: Int64) -> String {
        if bytes <= 0 { return L("settings.cache.none", "暂无缓存") }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - 栏目

struct NavPanelView: View {
    @ObservedObject var controller: BrowserController
    @ObservedObject var prefs = PlayerPreferences.shared
    @ObservedObject var layout = LayoutMetrics.shared

    private func move(path: String, offset: Int) {
        var paths = controller.orderedNavItems().map { $0.path }
        guard let index = paths.firstIndex(of: path) else { return }
        let target = index + offset
        guard target >= 0 && target < paths.count else { return }
        paths.remove(at: index)
        paths.insert(path, at: target)
        controller.applyNavOrder(paths)
    }

    var body: some View {
        let ordered = controller.orderedNavItems()
        let selectedCount = controller.navSelected.count
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: layout.spacing(5)) {
                HStack {
                    Text(L("nav.panel.alphaTitle", "浮层透明度"))
                        .layoutFont(.subheadline, weight: .medium)
                    Spacer()
                    Text(LF("nav.panel.alphaValue", "%1$d%%", Int((controller.overlayAlpha * 100).rounded())))
                        .layoutFont(.caption)
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { controller.overlayAlpha },
                        set: { controller.updateOverlayAlpha($0) }
                    ),
                    in: 0...1,
                    onEditingChanged: { editing in
                        if !editing { controller.persistOverlayAlpha() }
                    }
                )
                Text(L("nav.panel.alphaDesc", "控制底部导航栏、播放器标题栏等浮层的背景透明度；0% 完全透明，100% 不透明。"))
                    .layoutFont(.caption)
                    .foregroundStyle(.secondary)
                if selectedCount > controller.maxNavTabs {
                    Text(LF("nav.panel.countOver", "当前最多显示 %1$d 个，已选 %2$d 个，超出的不会显示。", controller.maxNavTabs, selectedCount))
                        .layoutFont(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(LF("nav.panel.countNormal", "最多显示 %1$d 个，已选 %2$d 个。勾选控制显示，用上下箭头调整顺序。", controller.maxNavTabs, selectedCount))
                        .layoutFont(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, layout.padding(16))
            .padding(.vertical, layout.padding(8))
            Divider()
            if ordered.isEmpty {
                VStack(spacing: layout.spacing(8)) {
                    Text(L("nav.panel.empty", "还没有读取到栏目，请稍后重试。"))
                        .foregroundStyle(.secondary)
                        .layoutFont(.callout)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(ordered.enumerated()), id: \.element.path) { index, item in
                            let checked = controller.navSelected.contains(item.path)
                            HStack(spacing: layout.spacing(10)) {
                                Button {
                                    controller.toggleNav(path: item.path, checked: !checked)
                                } label: {
                                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                                        .font(.system(size: layout.iconSize()))
                                        .frame(width: layout.controlHeight(), height: layout.controlHeight())
                                        .foregroundStyle(checked ? Color(argb: prefs.accentColor) : Color.white.opacity(0.55))
                                }
                                .buttonStyle(.plain)
                                .disabled(!checked && selectedCount >= controller.maxNavTabs)

                                Button {
                                    controller.selectTab(path: item.path)
                                } label: {
                                    Text(item.label)
                                        .layoutFont(.body)
                                        .foregroundStyle(.primary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    move(path: item.path, offset: -1)
                                } label: {
                                    Image(systemName: "arrow.up")
                                        .font(.system(size: layout.smallIconSize()))
                                        .frame(width: layout.controlHeight(), height: layout.controlHeight())
                                }
                                .buttonStyle(.plain)
                                .disabled(index == 0)
                                .help(L("nav.panel.moveUp", "上移"))

                                Button {
                                    move(path: item.path, offset: 1)
                                } label: {
                                    Image(systemName: "arrow.down")
                                        .font(.system(size: layout.smallIconSize()))
                                        .frame(width: layout.controlHeight(), height: layout.controlHeight())
                                }
                                .buttonStyle(.plain)
                                .disabled(index == ordered.count - 1)
                                .help(L("nav.panel.moveDown", "下移"))
                            }
                            .padding(.horizontal, layout.padding(16))
                            .padding(.vertical, layout.padding(8))
                            Divider()
                        }
                    }
                }
            }
        }
    }
}

private struct LoadingGlassPreview: View {
    let opacity: Double
    @ObservedObject private var layout = LayoutMetrics.shared

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.16, green: 0.22, blue: 0.33), Color(red: 0.28, green: 0.18, blue: 0.25)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            HStack(spacing: layout.spacing(8)) {
                ForEach(0..<3, id: \.self) { index in
                    RoundedRectangle(cornerRadius: layout.radius(5))
                        .fill(Color.white.opacity(index == 1 ? 0.30 : 0.18))
                        .frame(width: layout.size(44), height: layout.size(62))
                }
            }
            Rectangle()
                .fill(.ultraThinMaterial)
                .opacity(opacity)
            Color.black.opacity(0.06)
            VStack(spacing: layout.spacing(6)) {
                ProgressView()
                    .controlSize(.small)
                Text(L("site.loading", "正在加载…"))
                    .layoutFont(.caption)
                    .foregroundStyle(.white.opacity(0.95))
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: layout.size(112))
        .clipShape(RoundedRectangle(cornerRadius: layout.radius(9)))
        .overlay(
            RoundedRectangle(cornerRadius: layout.radius(9))
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .allowsHitTesting(false)
    }
}

struct SettingsCard<Content: View>: View {
    let content: () -> Content
    @ObservedObject private var layout = LayoutMetrics.shared

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.spacing(8)) {
            content()
        }
        .padding(layout.padding(16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: layout.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: layout.radius(10)).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
}
