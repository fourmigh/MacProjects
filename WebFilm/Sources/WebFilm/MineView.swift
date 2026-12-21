import SwiftUI
import PlayerKit

@MainActor
final class MineModel: ObservableObject {
    static let shared = MineModel()

    @Published var section = 0
    @Published var baseUrlInput = ""
    @Published var adBlock = true
    @Published var cacheSize: Int64?
    @Published var videoCacheSize: Int64 = 0
    @Published var confirmClearWeb = false
    @Published var confirmClearVideo = false
    @Published var tmdbKeyInput = ""

    private init() {}

    func sync(controller: BrowserController) {
        baseUrlInput = controller.settings.baseUrl
        adBlock = controller.settings.adBlockEnabled
        tmdbKeyInput = controller.settings.storedTmdbApiKey
    }

    func refreshCache(controller: BrowserController) {
        cacheSize = controller.webCacheSize()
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

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(Array(sectionTitles.enumerated()), id: \.offset) { index, item in
                    Button {
                        model.section = index
                    } label: {
                        Text(L(item.key, item.fallback))
                            .font(.system(size: 13, weight: model.section == index ? .semibold : .regular))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 7)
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
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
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
            model.refreshCache(controller: controller)
        }
        .alert(
            L("settings.clearWeb.title", "清除网页缓存"),
            isPresented: Binding(
                get: { model.confirmClearWeb },
                set: { model.confirmClearWeb = $0 }
            )
        ) {
            Button(L("common.cancel", "取消"), role: .cancel) {}
            Button(L("settings.clear.action", "清除"), role: .destructive) {
                model.confirmClearWeb = false
                controller.clearWebCache()
                model.refreshCache(controller: controller)
            }
        } message: {
            Text(L("settings.clearWeb.message", "删除页面和图片缓存？删除后需要重新下载。"))
        }
        .alert(
            L("settings.clearVideo.title", "清除视频缓存"),
            isPresented: Binding(
                get: { model.confirmClearVideo },
                set: { model.confirmClearVideo = $0 }
            )
        ) {
            Button(L("common.cancel", "取消"), role: .cancel) {}
            Button(L("settings.clear.action", "清除"), role: .destructive) {
                model.confirmClearVideo = false
                VideoDownloadManager.shared.clearAll()
                model.refreshCache(controller: controller)
            }
        } message: {
            Text(L("settings.clearVideo.message", "删除所有视频缓存和下载任务？"))
        }
    }

    // MARK: - 观看历史

    private var historyPanel: some View {
        HistoryPanel(
            entries: controller.history,
            onOpen: { entry in
                let nativePlayer = entry.lastPlayer == "media3" || entry.lastPlayer == "external"
                if !nativePlayer || entry.videoUrl.isEmpty {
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
            },
            onPlayExternal: { entry in
                controller.openHistoryExternally(entry)
            }
        )
    }

    // MARK: - 设置

    private var settingsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                domainCard
                PlayerDefaultSettingView {
                    controller.refreshUserScripts()
                    controller.reload()
                }
                PlayerGestureSettingView()
                PlayerAccentSettingView()
                adBlockCard
                tmdbCard
                webCacheCard
                videoCacheCard
                aboutCard
            }
            .padding(16)
        }
    }

    private var domainCard: some View {
        SettingsCard {
            Text(L("settings.domain.title", "网站域名"))
                .font(.headline)
            Text(L("settings.domain.desc", "站点换域名时在这里修改。分类路径沿用原站规则，换到不同模板的站点可能失效。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("https://…", text: $model.baseUrlInput)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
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
                .buttonStyle(.borderedProminent)
                Button(L("settings.domain.reset", "恢复默认")) {
                    model.baseUrlInput = SettingsStore.defaultBaseUrl
                    controller.changeBaseUrl(SettingsStore.defaultBaseUrl)
                    controller.toast(L("toast.domainReset", "已恢复默认域名"))
                    controller.returnToWebHome()
                }
            }
        }
    }

    private var adBlockCard: some View {
        SettingsCard {
            Toggle(isOn: Binding(
                get: { model.adBlock },
                set: { enabled in
                    model.adBlock = enabled
                    controller.setAdBlock(enabled)
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("settings.adBlock.title", "广告拦截"))
                        .font(.headline)
                    Text(L("settings.adBlock.desc", "隐藏广告位与广告样式，不影响播放器"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
        }
    }

    private var tmdbCard: some View {
        SettingsCard {
            Text(L("settings.tmdb.title", "TMDb API Key"))
                .font(.headline)
            Text(L("settings.tmdb.desc", "用于系列电影自动整合，保存在系统钥匙串（Keychain）。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField(L("settings.tmdb.placeholder", "32 位 API Key"), text: $model.tmdbKeyInput)
                    .textFieldStyle(.roundedBorder)
                Button(L("settings.save", "保存")) {
                    if controller.settings.saveTmdbApiKey(model.tmdbKeyInput) {
                        model.tmdbKeyInput = controller.settings.storedTmdbApiKey
                        controller.toast(L("toast.saved", "已保存"))
                    } else {
                        controller.toast(L("toast.saveFailed", "保存失败，请检查钥匙串权限"))
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var webCacheCard: some View {
        SettingsCard {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("settings.webCache.title", "网页缓存"))
                        .font(.headline)
                    Text(L("settings.webCache.desc", "页面和图片缓存在本地，点右上角刷新才会重新下载。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(cacheSizeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("settings.clear.action", "清除")) {
                    model.confirmClearWeb = true
                }
            }
        }
    }

    private var videoCacheCard: some View {
        SettingsCard {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("settings.videoCache.title", "视频缓存"))
                        .font(.headline)
                    Text(L("settings.videoCache.desc", "播放和下载共用的视频缓存，不会自动清理，需要时手动清除。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(LF("settings.videoCache.used", "已用 %1$@", formatCacheSize(model.videoCacheSize)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("settings.clear.action", "清除")) {
                    model.confirmClearVideo = true
                }
            }
        }
    }

    private var aboutCard: some View {
        SettingsCard {
            Text(L("settings.about.title", "关于"))
                .font(.headline)
            Text(L("settings.about.version", "WebFilm 1.0"))
            Text(L("settings.about.desc", "只做网页封装，不修改影片资源。播放和下载产生的视频缓存仅保存在本机，可在上方手动清除；视频内容由站点提供，版权归其合法持有人所有。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var cacheSizeText: String {
        if let size = model.cacheSize {
            return LF("settings.webCache.used", "已用 %1$@", formatCacheSize(size))
        }
        return L("settings.cache.calculating", "正在计算…")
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
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(L("nav.panel.alphaTitle", "浮层透明度"))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(LF("nav.panel.alphaValue", "%1$d%%", Int((controller.overlayAlpha * 100).rounded())))
                        .font(.caption)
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
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if selectedCount > controller.maxNavTabs {
                    Text(LF("nav.panel.countOver", "当前最多显示 %1$d 个，已选 %2$d 个，超出的不会显示。", controller.maxNavTabs, selectedCount))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(LF("nav.panel.countNormal", "最多显示 %1$d 个，已选 %2$d 个。勾选控制显示，用上下箭头调整顺序。", controller.maxNavTabs, selectedCount))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            if ordered.isEmpty {
                VStack(spacing: 8) {
                    Text(L("nav.panel.empty", "还没有读取到栏目，请等待页面加载完成。"))
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(ordered.enumerated()), id: \.element.path) { index, item in
                            let checked = controller.navSelected.contains(item.path)
                            HStack(spacing: 10) {
                                Button {
                                    controller.toggleNav(path: item.path, checked: !checked)
                                } label: {
                                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                                        .font(.system(size: 17))
                                        .foregroundStyle(checked ? Color(argb: prefs.accentColor) : Color.white.opacity(0.55))
                                }
                                .buttonStyle(.plain)
                                .disabled(!checked && selectedCount >= controller.maxNavTabs)

                                Button {
                                    controller.selectTab(path: item.path)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.label)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                        Text(item.path)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    move(path: item.path, offset: -1)
                                } label: {
                                    Image(systemName: "arrow.up")
                                        .frame(width: 26, height: 26)
                                }
                                .buttonStyle(.plain)
                                .disabled(index == 0)
                                .help(L("nav.panel.moveUp", "上移"))

                                Button {
                                    move(path: item.path, offset: 1)
                                } label: {
                                    Image(systemName: "arrow.down")
                                        .frame(width: 26, height: 26)
                                }
                                .buttonStyle(.plain)
                                .disabled(index == ordered.count - 1)
                                .help(L("nav.panel.moveDown", "下移"))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            Divider()
                        }
                    }
                }
            }
        }
    }
}

struct SettingsCard<Content: View>: View {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
}
