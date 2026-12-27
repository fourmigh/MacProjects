import AppKit
import Combine
import WebKit
import PlayerKit
import MovieDb

/// 应用核心：持有 WebView、栏目、历史、播放器/下载联动等全部业务状态。
@MainActor
final class BrowserController: NSObject, ObservableObject {
    static let shared = BrowserController()

    let settings: SettingsStore
    let historyStore: HistoryStore
    let playerPreferences = PlayerPreferences.shared
    let network = NetworkMonitor()

    private(set) var webView: WKWebView!

    @Published var history: [HistoryEntry] = []
    @Published var navItems: [NavItem] = []
    @Published var navReady = false
    @Published var overlayAlpha: Float = 0.82
    @Published var navOrder: [String] = []
    @Published var navSelected: Set<String> = []
    @Published var navSelectionTouched = false
    @Published var pageTitle = ""
    @Published var progress = 0
    @Published var isPlayingPage = false
    @Published var lines: [VideoLine] = []
    @Published var canGoBack = false
    @Published var isOffline = false

    // 主界面 UI 状态
    @Published var selectedPath = "/index.html"
    @Published var showMine = false
    @Published var searchResult = false
    @Published var showSearchDialog = false
    @Published var showLines = false
    @Published var toastMessage: String?
    @Published var searchHomeKeyword = ""
    @Published var searchDialogKeyword = ""

    let maxNavTabs = 8

    private var allowedRoots: Set<String> = ["1cbh.cc"]
    private var autoPlayUrl: String?
    private var lastAutoDownloadAt: Int64 = 0
    private var identifiedSeries: Set<String> = []
    private var observations: [NSKeyValueObservation] = []
    private var networkCancellable: AnyCancellable?
    private var hasLoadedAnyPage = false
    private var didEnterOfflineMode = false
    private var toastWorkItem: DispatchWorkItem?
    private var navTimeoutWorkItem: DispatchWorkItem?
    private var lastHistoryClearPending = false
    private var contentBottomInsetDp: CGFloat = 0

    private override init() {
        let settings = SettingsStore()
        self.settings = settings
        self.historyStore = HistoryStore()
        self.overlayAlpha = settings.overlayAlpha
        super.init()

        allowedRoots.insert(SettingsStore.rootDomain(settings.baseUrl))
        history = historyStore.load()
        overlayAlpha = settings.overlayAlpha
        navItems = loadNav()
        navReady = settings.navCacheBase == settings.baseUrl &&
            !settings.navCacheJson.isEmpty &&
            parseNav(settings.navCacheJson).count >= 3
        navOrder = loadNavOrder()
        navSelected = loadNavSelected()
        navSelectionTouched = settings.navSelectionTouched
        PlayerEvents.overlayAlpha = overlayAlpha
        PlayerEvents.listener = self
        PlayerEvents.repairHandler = { [weak self] request, callback in
            Task { @MainActor in
                let ok = await self?.repairEpisode(request) ?? false
                callback(ok)
            }
        }
        PlayerEvents.prepareEpisode = { [weak self] historyKey, episodeKey, episodeName, url in
            Task { @MainActor in
                self?.prepareEpisodeForPlayback(
                    historyKey: historyKey,
                    episodeKey: episodeKey,
                    episodeName: episodeName,
                    url: url
                )
            }
        }

        networkCancellable = network.$hasUpdate
            .combineLatest(network.$isConnected)
            .receive(on: RunLoop.main)
            .sink { [weak self] updated, connected in
                guard let self else { return }
                self.isOffline = updated && !connected
                if self.isOffline && !self.hasLoadedAnyPage {
                    self.webView?.stopLoading()
                    self.enterOfflineMode()
                }
            }

        webView = createWebView()
        applyAdBlockRules()
        if navReady {
            normalizeNavConfig()
            selectedPath = orderedNavItems().first { navSelected.contains($0.path) }?.path ?? "/index.html"
        }
        if !navReady {
            scheduleNavTimeout()
        }

        let startPath = orderedNavItems().first { navSelected.contains($0.path) }?.path
        if let startPath {
            selectedPath = startPath
            loadTab(startPath)
        } else if navItems.count < 3 {
            loadTab("/index.html")
        } else {
            selectedPath = "/index.html"
            webView.loadHTMLString("<html><body style=\"background:#0e0e12\"></body></html>", baseURL: nil)
        }

        HistorySyncService.shared.attach(controller: self)
    }

    // MARK: - WebView 装配

    private func createWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.add(self, name: "webfilm")

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = VideoDownloadManager.userAgent
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.underPageBackgroundColor = NSColor(red: 0.055, green: 0.055, blue: 0.07, alpha: 1)
        wv.setValue(false, forKey: "drawsBackground")

        observations.append(wv.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            let value = Int((view.estimatedProgress * 100).rounded())
            Task { @MainActor in
                guard let self else { return }
                self.progress = value
                if value >= 100 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                        self?.extractNav()
                    }
                }
            }
        })
        observations.append(wv.observe(\.title, options: [.new]) { [weak self] view, _ in
            let title = view.title ?? ""
            Task { @MainActor in
                self?.pageTitle = self?.cleanTitle(title) ?? ""
            }
        })
        observations.append(wv.observe(\.url, options: [.new]) { [weak self] view, _ in
            let back = view.canGoBack
            Task { @MainActor in
                self?.canGoBack = back
            }
        })
        observations.append(wv.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
            let back = view.canGoBack
            Task { @MainActor in
                self?.canGoBack = back
            }
        })
        return wv
    }

    /// 每次加载前刷新文档开始脚本（默认播放器可能已经改变）。
    func refreshUserScripts() {
        guard let webView else { return }
        let ucc = webView.configuration.userContentController
        ucc.removeAllUserScripts()
        let source = PageInjector.configScript(defaultPlayer: playerPreferences.defaultPlayer.storedName) +
            "\n" + PageInjector.pauseWhenHiddenJs
        ucc.addUserScript(WKUserScript(
            source: source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
    }

    private func applyAdBlockRules(completion: (() -> Void)? = nil) {
        guard let webView else {
            completion?()
            return
        }
        let ucc = webView.configuration.userContentController
        ucc.removeAllContentRuleLists()
        guard settings.adBlockEnabled else {
            completion?()
            return
        }
        let rules = #"[{"trigger":{"url-filter":"ads\\.min\\.css"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "WebFilmAds",
            encodedContentRuleList: rules
        ) { list, _ in
            DispatchQueue.main.async {
                if let list {
                    ucc.add(list)
                }
                completion?()
            }
        }
    }

    func setAdBlock(_ enabled: Bool) {
        settings.adBlockEnabled = enabled
        applyAdBlockRules { [weak self] in
            guard let self else { return }
            self.reload()
            self.toast(enabled ? L("toast.adBlockOn", "已开启广告拦截") : L("toast.adBlockOff", "已关闭广告拦截"))
        }
    }

    // MARK: - 页面加载

    func tabUrl(_ path: String) -> String {
        settings.baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path
    }

    private func loadURL(_ string: String) {
        guard let url = URL(string: string) else { return }
        refreshUserScripts()
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        webView.load(request)
    }

    func loadTab(_ path: String) {
        lastHistoryClearPending = true
        loadURL(tabUrl(path))
    }

    func load(url: String) {
        allowedRoots.insert(SettingsStore.rootDomain(url))
        loadURL(url)
    }

    func reload() {
        guard let url = webView.url else { return }
        refreshUserScripts()
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        webView.load(request)
    }

    func goBack() -> Bool {
        guard webView.canGoBack else { return false }
        webView.goBack()
        return true
    }

    func handleBack() {
        if bottomNavItems().isEmpty && searchResult,
           let url = webView.url?.absoluteString, url.contains("/search/") {
            searchResult = false
            return
        }
        if !goBack() && bottomNavItems().isEmpty && searchResult {
            searchResult = false
        }
    }

    func search(keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var comps = URLComponents(string: tabUrl("/search/index.html"))
        comps?.queryItems = [URLQueryItem(name: "keyword", value: trimmed)]
        guard let url = comps?.url?.absoluteString else { return }
        searchResult = true
        showMine = false
        load(url: url)
    }

    func changeBaseUrl(_ baseUrl: String) {
        settings.baseUrl = baseUrl
        allowedRoots.insert(SettingsStore.rootDomain(baseUrl))
        settings.clearNav()
        navTimeoutWorkItem?.cancel()
        navItems = fallbackNav()
        navOrder = []
        navSelected = []
        navSelectionTouched = false
        settings.navSelectionTouched = false
        navReady = false
        selectedPath = "/index.html"
        searchResult = false
        scheduleNavTimeout()
        loadTab("/index.html")
    }

    func clearWebCache() {
        let dataTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        WKWebsiteDataStore.default().removeData(ofTypes: dataTypes, modifiedSince: .distantPast) { [weak self] in
            URLCache.shared.removeAllCachedResponses()
            DispatchQueue.main.async {
                self?.toast(L("toast.webCacheCleared", "网页缓存已清除"))
            }
        }
    }

    func webCacheSize() -> Int64 {
        var total: Int64 = Int64(URLCache.shared.currentDiskUsage)
        let fm = FileManager.default
        let bundleId = Bundle.main.bundleIdentifier ?? "com.caojun.webfilm"
        let home = fm.homeDirectoryForCurrentUser
        let dirs = [
            home.appendingPathComponent("Library/WebKit/\(bundleId)", isDirectory: true),
            home.appendingPathComponent("Library/Caches/\(bundleId)", isDirectory: true),
        ]
        for dir in dirs {
            total += Self.directorySize(dir)
        }
        return total
    }

    static func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func setContentBottomInset(_ dp: CGFloat) {
        if abs(contentBottomInsetDp - dp) < 0.5 { return }
        contentBottomInsetDp = dp
        applyContentBottomInset()
    }

    private func applyContentBottomInset() {
        evaluate(PageInjector.contentBottomInsetScript(dp: Float(contentBottomInsetDp)))
    }

    func selectTab(path: String) {
        showMine = false
        selectedPath = path
        let target = tabUrl(path)
        let current = webView.url?.absoluteString ?? ""
        if current.hasPrefix(target) {
            evaluate("window.scrollTo(0, 0);")
        } else {
            loadTab(path)
        }
    }

    func returnToWebHome() {
        showMine = false
        if let first = bottomNavItems().first {
            selectTab(path: first.path)
        } else {
            searchResult = false
        }
    }

    func scrollToTop() {
        evaluate("window.scrollTo(0, 0);")
    }

    func toast(_ message: String) {
        toastMessage = message
        toastWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            if self?.toastMessage == message {
                self?.toastMessage = nil
            }
        }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
    }

    func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    // MARK: - 离线模式

    private func enterOfflineMode() {
        showMine = true
        searchResult = false
        MineModel.shared.section = 0
        if !didEnterOfflineMode {
            didEnterOfflineMode = true
            toast(L("toast.offlineMode", "当前离线，已进入观看历史，可播放已下载的视频"))
        }
    }

    private func effectiveVideoUrl(_ entry: HistoryEntry) -> String {
        if !entry.videoUrl.isEmpty { return entry.videoUrl }
        if let episode = entry.episodes[entry.episodeKey], !episode.videoUrl.isEmpty {
            return episode.videoUrl
        }
        return ""
    }

    private func isLocallyCompleted(_ url: String) -> Bool {
        if url.isEmpty { return false }
        if case .completed = VideoDownloadManager.shared.status(for: url) {
            return true
        }
        return false
    }

    private func hasCompletedLocalDownload(_ entry: HistoryEntry) -> Bool {
        isLocallyCompleted(effectiveVideoUrl(entry))
    }

    // MARK: - JS 执行与提取

    private func evaluate(_ js: String) {
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    private func pauseWebVideos() {
        evaluate(PageInjector.pauseVideosJs)
    }

    private func extractFromPage(expectedUrl: String) {
        guard let current = webView.url?.absoluteString else { return }
        if current != expectedUrl || !current.contains("/p/") { return }
        evaluate(PageInjector.extractLinesJs)
        evaluate(PageInjector.extractMetaJs)
    }

    private func extractNav() {
        guard let current = webView.url?.absoluteString else { return }
        if current.contains("/p/") { return }
        guard let host = URL(string: current)?.host?.lowercased() else { return }
        if !isAllowedHost(host) { return }
        evaluate(PageInjector.extractNavJs)
    }

    private func isAllowedHost(_ host: String) -> Bool {
        let h = host.lowercased()
        return allowedRoots.contains { root in
            !root.isEmpty && (h == root || h.hasSuffix(".\(root)"))
        }
    }

    // MARK: - 导航/栏目配置

    private func scheduleNavTimeout() {
        navTimeoutWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if !self.navReady {
                if self.navItems.isEmpty { self.navItems = self.fallbackNav() }
                self.navReady = true
                self.normalizeNavConfig()
            }
        }
        navTimeoutWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
    }

    private func fallbackNav() -> [NavItem] {
        [NavItem(label: L("nav.home", "首页"), path: "/index.html", iconKey: "home")]
    }

    private func loadNav() -> [NavItem] {
        let cached = settings.navCacheJson
        if settings.navCacheBase == settings.baseUrl, !cached.isEmpty {
            let items = parseNav(cached)
            if items.count >= 3 { return items }
        }
        return fallbackNav()
    }

    private func applyNav(_ json: String) {
        let items = parseNav(json)
        if items.count < 3 { return }
        navReady = true
        navTimeoutWorkItem?.cancel()
        let serialized = navToJson(items)
        if serialized != settings.navCacheJson || settings.navCacheBase != settings.baseUrl {
            settings.saveNav(baseUrl: settings.baseUrl, json: serialized)
        }
        if items != navItems {
            navItems = items
        }
        normalizeNavConfig()
    }

    func orderedNavItems() -> [NavItem] {
        let byPath = Dictionary(uniqueKeysWithValues: navItems.map { ($0.path, $0) })
        let ordered = navOrder.compactMap { byPath[$0] }
        let remaining = navItems.filter { !navOrder.contains($0.path) }
        return ordered + remaining
    }

    func bottomNavItems() -> [NavItem] {
        orderedNavItems()
            .filter { navSelected.contains($0.path) }
            .prefix(maxNavTabs)
            .map { $0 }
    }

    func updateOverlayAlpha(_ value: Float) {
        overlayAlpha = min(max(value, 0), 1)
        PlayerEvents.overlayAlpha = overlayAlpha
    }

    func persistOverlayAlpha() {
        settings.overlayAlpha = overlayAlpha
        playerPreferences.titleAlpha = overlayAlpha
    }

    func toggleNav(path: String, checked: Bool) {
        if checked {
            if navSelected.count >= maxNavTabs {
                toast(LF("toast.navLimit", "当前最多显示 %1$d 个栏目", maxNavTabs))
                return
            }
            navSelected.insert(path)
        } else {
            navSelected.remove(path)
        }
        navSelectionTouched = true
        settings.navSelectionTouched = true
        settings.saveNavConfig(order: navOrder, selected: navSelected)
        normalizeNavConfig()
    }

    func applyNavOrder(_ paths: [String]) {
        if paths == navOrder { return }
        navOrder = paths
        navSelectionTouched = true
        settings.navSelectionTouched = true
        settings.saveNavConfig(order: navOrder, selected: navSelected)
    }

    private func loadNavOrder() -> [String] {
        settings.navOrder.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    private func loadNavSelected() -> Set<String> {
        Set(settings.navSelected.split(separator: "\n").map(String.init).filter { !$0.isEmpty })
    }

    private func normalizeNavConfig() {
        let paths = navItems.map { $0.path }
        let pathSet = Set(paths)
        let order = (navOrder.filter { pathSet.contains($0) } + paths.filter { !navOrder.contains($0) })
        var seen = Set<String>()
        let distinctOrder = order.filter { seen.insert($0).inserted }
        let selected = navSelected.filter { pathSet.contains($0) }
        if distinctOrder != navOrder { navOrder = distinctOrder }
        if selected != navSelected { navSelected = selected }
        settings.saveNavConfig(order: navOrder, selected: navSelected)
        ensureSelectedPathValid()
    }

    private func ensureSelectedPathValid() {
        let items = bottomNavItems()
        guard !items.isEmpty else { return }
        if !items.contains(where: { $0.path == selectedPath }) {
            let first = items[0]
            selectedPath = first.path
            if navReady {
                loadTab(first.path)
            }
        }
    }

    private func parseNav(_ json: String) -> [NavItem] {
        guard let data = json.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var seen = Set<String>()
        var result: [NavItem] = []
        for item in array {
            let label = String((item["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(12))
            var path = String((item["path"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
            if label.isEmpty || path.isEmpty { continue }
            if !path.hasPrefix("/") { path = "/" + path }
            if !seen.insert(path).inserted { continue }
            result.append(NavItem(label: label, path: path, iconKey: iconKeyFor(label)))
            if result.count >= 12 { break }
        }
        return result
    }

    private func navToJson(_ items: [NavItem]) -> String {
        let array = items.map { ["name": $0.label, "path": $0.path] }
        guard let data = try? JSONSerialization.data(withJSONObject: array),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    private func iconKeyFor(_ label: String) -> String {
        if label.contains("首页") || label.contains("主页") { return "home" }
        if label.contains("电影") { return "movie" }
        if label.contains("电视剧") || label.contains("剧集") || label.contains("连续剧") { return "tv" }
        if label.contains("综艺") { return "variety" }
        if label.contains("动漫") || label.contains("动画") { return "anime" }
        if label.contains("短剧") { return "short" }
        if label.contains("资讯") || label.contains("新闻") { return "news" }
        if label.contains("专题") { return "star" }
        return "default"
    }

    // MARK: - JS 消息处理

    private func handleMessage(_ body: [String: Any]) {
        guard let type = body["type"] as? String else { return }
        switch type {
        case "playClick":
            let href = body["href"] as? String ?? ""
            let videoUrl = body["videoUrl"] as? String ?? ""
            let episodeName = body["episodeName"] as? String ?? ""
            handlePlayClick(href: href, videoUrl: videoUrl, episodeName: episodeName)
        case "lines":
            let json = body["json"] as? String ?? "[]"
            handleLines(json: json)
        case "meta", "pageMeta":
            let data: [String: Any]
            if let json = body["json"] as? String,
               let raw = json.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
                data = parsed
            } else {
                data = body
            }
            guard let url = webView.url?.absoluteString, url.contains("/p/") else { return }
            recordHistory(
                url: url,
                rawTitle: data["title"] as? String ?? "",
                episode: data["episode"] as? String ?? ""
            )
        case "progress":
            let position = (body["positionMs"] as? NSNumber)?.int64Value ?? 0
            let duration = (body["durationMs"] as? NSNumber)?.int64Value ?? 0
            let episode = body["episode"] as? String ?? ""
            handleProgress(positionMs: position, durationMs: duration, episodeName: episode)
        case "nav":
            let json = body["json"] as? String ?? "[]"
            guard let url = webView.url?.absoluteString, !url.contains("/p/") else { return }
            applyNav(json)
        default:
            break
        }
    }

    private func handlePlayClick(href: String, videoUrl: String, episodeName: String) {
        let player = playerPreferences.defaultPlayer
        if player == .web { return }
        guard let target = absoluteUrl(href) else { return }
        if !videoUrl.isEmpty {
            let line = VideoLine(
                name: episodeName.isEmpty ? L("lines.default", "默认线路") : episodeName,
                url: videoUrl
            )
            switch player {
            case .media3:
                openWithMedia3At(line, pageUrl: target)
            case .external:
                rememberPlayChoice(
                    key: historyKey(target),
                    videoUrl: videoUrl,
                    player: "external",
                    pageUrl: target,
                    episodeId: "",
                    episodeName: episodeName
                )
                openExternally(line)
            case .web:
                break
            }
        } else {
            autoPlayUrl = target
            load(url: target)
        }
    }

    private func handleLines(json: String) {
        guard isPlayingPage else { return }
        lines = parseLines(json)
        guard let url = webView.url?.absoluteString, url.contains("/p/") else {
            autoPlayIfReady()
            return
        }
        let (key, epKey) = historyTarget(url)
        let entry = historyStore.load().first { $0.key == key }
        let isSeriesEntry = (entry?.seriesId ?? 0) > 0 && key.hasPrefix("series:")
        if isSeriesEntry {
            historyStore.setVideoUrl(key: key, videoUrl: currentVideoUrl(), episodeKey: epKey)
        } else {
            historyStore.setVideoUrl(key: key, videoUrl: currentVideoUrl())
            seedEpisodes(key: key, pageUrl: url, lines: lines)
        }
        refreshHistory()
        autoPlayIfReady()
    }

    private func handleProgress(positionMs: Int64, durationMs: Int64, episodeName: String) {
        guard let url = webView.url?.absoluteString, url.contains("/p/"), durationMs > 0 else { return }
        let (key, epKey) = historyTarget(url)
        historyStore.updateProgress(
            key: key,
            episodeKey: epKey,
            episodeName: episodeName,
            positionMs: positionMs,
            durationMs: durationMs,
            videoUrl: currentVideoUrl(),
            url: url
        )
        refreshHistory()
    }

    private func autoPlayIfReady() {
        guard let pending = autoPlayUrl else { return }
        guard let current = webView.url?.absoluteString, current == pending else { return }
        autoPlayUrl = nil
        let player = playerPreferences.defaultPlayer
        if player == .web { return }
        guard let line = lines.first(where: { $0.current }) ?? lines.first else { return }
        switch player {
        case .media3:
            openWithMedia3At(line, pageUrl: current)
        case .external:
            rememberPlayChoice(
                key: historyKey(current),
                videoUrl: line.url,
                player: "external",
                pageUrl: current,
                episodeId: "",
                episodeName: line.name
            )
            openExternally(line)
        case .web:
            break
        }
        autoDownloadOnWifi(force: true)
    }

    private func parseLines(_ json: String) -> [VideoLine] {
        guard let data = json.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var seen = Set<String>()
        var result: [VideoLine] = []
        for (index, item) in array.enumerated() {
            guard let url = item["url"] as? String, url.hasPrefix("http") else { continue }
            if seen.contains(url) { continue }
            seen.insert(url)
            let rawName = item["name"] as? String ?? ""
            let name = rawName.isEmpty ? LF("lines.unnamed", "第 %1$d 集", index + 1) : rawName
            result.append(VideoLine(
                name: name,
                url: url,
                id: item["id"] as? String ?? "",
                current: item["current"] as? Bool ?? false
            ))
        }
        return result
    }

    private func seedEpisodes(key: String, pageUrl: String, lines: [VideoLine]) {
        let sid = pageUrl.firstMatch("/p/\\d+/(\\d+)")?[1] ?? ""
        let seeds: [EpisodeSeed] = lines.compactMap { line in
            if line.id.isEmpty || line.url.isEmpty { return nil }
            return EpisodeSeed(id: line.id, name: line.name, videoUrl: line.url)
        }
        if seeds.isEmpty { return }
        historyStore.seedEpisodes(
            key: key,
            title: pageTitle,
            pageUrl: pageUrl,
            sid: sid,
            seeds: seeds
        )
    }

    private func currentVideoUrl() -> String {
        lines.first(where: { $0.current })?.url ?? lines.first?.url ?? ""
    }

    private func absoluteUrl(_ href: String) -> String? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if let url = URL(string: trimmed), url.scheme != nil {
            return url.absoluteString
        }
        guard let base = URL(string: settings.baseUrl) else { return nil }
        return URL(string: trimmed, relativeTo: base)?.absoluteString
    }

    private func historyKey(_ url: String) -> String {
        historyTarget(url).0
    }

    private func episodeKey(_ url: String) -> String {
        historyTarget(url).1
    }

    /// 播放页地址 -> (历史 key, 集 key)。
    private func historyTarget(_ url: String) -> (String, String) {
        guard let videoId = url.firstMatch("/p/(\\d+)")?[1] else {
            return (url, "0")
        }
        let path = URLComponents(string: url)?.path ?? URL(string: url)?.path ?? ""
        let parts = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .split(separator: "/")
            .map(String.init)
        let urlEpisodeKey = parts.count > 3 && !parts[3].isEmpty ? parts[3] : "0"
        let seriesKey = historyStore.load().first {
            $0.key.hasPrefix("series:") && $0.seriesId > 0 && $0.episodes[videoId] != nil
        }?.key
        if let seriesKey {
            return (seriesKey, videoId)
        }
        return ("p:\(videoId)", urlEpisodeKey)
    }

    private func cleanTitle(_ raw: String) -> String {
        var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { return "" }
        if let match = title.firstMatch("正在播放《(.+?)》"), match.count > 1 {
            let inner = match[1].trimmingCharacters(in: .whitespacesAndNewlines)
            return String(inner.prefix(80))
        }
        for marker in [" - 茶杯狐", "-茶杯狐", "_茶杯狐", "-免费高清", "免费高清在线"] {
            if let range = title.range(of: marker) {
                title = String(title[..<range.lowerBound])
            }
        }
        return String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    }

    private func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private func refreshHistory() {
        history = historyStore.load()
    }

    /// 局域网同步合并了 Android 端的历史后刷新列表；停留在「我的」页时提示一下来源。
    func historyDidSyncFromRemote(deviceName: String) {
        refreshHistory()
        if showMine {
            toast(LF("sync.toast.received", "已与 %1$@ 同步", deviceName))
        }
    }

    // MARK: - 历史记录

    private func recordHistory(url: String, rawTitle: String, episode: String) {
        guard url.contains("/p/") else { return }
        let title = cleanTitle(rawTitle.isEmpty ? pageTitle : rawTitle)
        if title.isEmpty { return }
        let (key, epKey) = historyTarget(url)
        let isSeries = key.hasPrefix("series:")
        let existing = historyStore.load().first { $0.key == key }

        if let existing {
            let saved = existing.episodes[epKey]
            let nextEpisode: String
            if isSeries {
                let savedName = saved?.episodeName ?? ""
                nextEpisode = savedName.isEmpty ? existing.episodeName : savedName
            } else if !episode.isEmpty {
                nextEpisode = episode
            } else if existing.episodeKey == epKey {
                nextEpisode = existing.episodeName
            } else {
                nextEpisode = saved?.episodeName ?? ""
            }
            var episodes = existing.episodes
            if var saved {
                if !isSeries && !nextEpisode.isEmpty {
                    saved.episodeName = nextEpisode
                }
                if !url.isEmpty { saved.url = url }
                episodes[epKey] = saved
            }
            let current = currentVideoUrl()
            let videoUrl: String
            if !current.isEmpty {
                videoUrl = current
            } else if let savedVideo = saved?.videoUrl, !savedVideo.isEmpty {
                videoUrl = savedVideo
            } else if existing.episodeKey == epKey {
                videoUrl = existing.videoUrl
            } else {
                videoUrl = ""
            }
            let next = HistoryEntry(
                key: key,
                title: isSeries ? existing.title : title,
                url: url,
                updatedAt: nowMs(),
                episodeName: nextEpisode,
                positionMs: saved?.positionMs ?? 0,
                durationMs: saved?.durationMs ?? 0,
                episodeKey: epKey,
                episodes: episodes,
                videoUrl: videoUrl,
                lastPlayer: existing.lastPlayer,
                seriesId: existing.seriesId,
                seriesName: existing.seriesName,
                seriesOrder: existing.seriesOrder
            )
            if next != existing {
                historyStore.record(next)
                refreshHistory()
            }
            if !isSeries && epKey == "0" {
                identifySeries(key: key, title: title)
            }
            return
        }

        historyStore.record(HistoryEntry(
            key: key,
            title: title,
            url: url,
            updatedAt: nowMs(),
            episodeName: episode,
            episodeKey: epKey,
            videoUrl: currentVideoUrl()
        ))
        refreshHistory()
        if epKey == "0" {
            identifySeries(key: key, title: title)
        }
    }

    // MARK: - 播放

    func openHistory(_ entry: HistoryEntry) {
        let latest = historyStore.load().first { $0.key == entry.key } ?? entry
        autoDownloadOnWifi(force: true)
        // 本地已下载完成时，不管上次播放器是什么都直接离线本地播放
        if hasCompletedLocalDownload(latest) {
            openHistoryWithMedia3(latest)
            return
        }
        switch PlayerType.fromStored(latest.lastPlayer) {
        case .media3:
            if !latest.videoUrl.isEmpty {
                openHistoryWithMedia3(latest)
            } else {
                openHistoryInWeb(latest, rememberPlayer: false)
            }
        case .external:
            if !latest.videoUrl.isEmpty {
                openHistoryExternally(latest)
            } else {
                openHistoryInWeb(latest, rememberPlayer: false)
            }
        case .web:
            openHistoryInWeb(latest)
        }
    }

    func openEpisode(_ entry: HistoryEntry, episodeKey: String) {
        let latest = historyStore.load().first { $0.key == entry.key } ?? entry
        guard let episode = latest.episodes[episodeKey] else { return }
        if needsSourceRepair(latest, episodeKey: episodeKey, episode: episode) && !isLocallyCompleted(episode.videoUrl) {
            let request = PlayerRepairRequest(
                historyKey: latest.key,
                episodeKey: episodeKey,
                title: latest.title,
                episodeName: episode.episodeName
            )
            Task {
                let ok = await repairEpisode(request)
                if !ok { toast(L("toast.noSource", "没有可用线路")) }
            }
            return
        }
        historyStore.updatePage(
            key: latest.key,
            url: episode.url,
            episodeKey: episodeKey,
            episodeName: episode.episodeName
        )
        refreshHistory()
        autoDownloadOnWifi(force: true)
        if !episode.videoUrl.isEmpty {
            let startMs = episode.durationMs > 0 && episode.positionMs > episode.durationMs - 30_000
                ? 0 : episode.positionMs
            historyStore.setLastPlayer(key: latest.key, player: "media3")
            refreshHistory()
            ensureDownload(url: episode.videoUrl, title: latest.title, episode: episode.episodeName)
            PlayerLauncher.launch(
                url: episode.videoUrl,
                title: latest.title,
                episodeName: episode.episodeName.isEmpty ? latest.title : episode.episodeName,
                historyKey: latest.key,
                episodeKey: episodeKey,
                referer: settings.baseUrl,
                startMs: startMs,
                episodes: episodeList(latest),
                titleAlpha: settings.overlayAlpha
            )
            pauseWebVideos()
        } else if !episode.url.isEmpty {
            historyStore.setLastPlayer(key: latest.key, player: "web")
            refreshHistory()
            load(url: episode.url)
        }
    }

    func openHistoryInWeb(_ entry: HistoryEntry, rememberPlayer: Bool = true) {
        autoDownloadOnWifi(force: true)
        if rememberPlayer {
            historyStore.setLastPlayer(key: entry.key, player: "web")
            refreshHistory()
        }
        load(url: entry.url)
    }

    func setCurrentPlayer(_ player: String) {
        guard let url = webView.url?.absoluteString, url.contains("/p/") else { return }
        historyStore.setLastPlayer(key: historyTarget(url).0, player: player)
        refreshHistory()
    }

    func openHistoryWithMedia3(_ entry: HistoryEntry) {
        let videoUrl = effectiveVideoUrl(entry)
        if videoUrl.isEmpty {
            toast(L("toast.noVideoUrl", "这条记录还没有视频地址，请先用 App 内播放一次"))
            return
        }
        if let episode = entry.episodes[entry.episodeKey],
           needsSourceRepair(entry, episodeKey: entry.episodeKey, episode: episode),
           !isLocallyCompleted(videoUrl) {
            let request = PlayerRepairRequest(
                historyKey: entry.key,
                episodeKey: entry.episodeKey,
                title: entry.title,
                episodeName: episode.episodeName
            )
            Task {
                let ok = await repairEpisode(request)
                if !ok { toast(L("toast.noSource", "没有可用线路")) }
            }
            return
        }
        historyStore.setLastPlayer(key: entry.key, player: "media3")
        historyStore.setVideoUrl(key: entry.key, videoUrl: videoUrl, episodeKey: entry.episodeKey)
        refreshHistory()
        ensureDownload(url: videoUrl, title: entry.title, episode: entry.episodeName)
        autoDownloadOnWifi(force: true)
        let startMs = entry.durationMs > 0 && entry.positionMs > entry.durationMs - 30_000
            ? 0 : entry.positionMs
        PlayerLauncher.launch(
            url: videoUrl,
            title: entry.title,
            episodeName: entry.episodeName.isEmpty ? entry.title : entry.episodeName,
            historyKey: entry.key,
            episodeKey: entry.episodeKey,
            referer: settings.baseUrl,
            startMs: startMs,
            episodes: episodeList(entry),
            titleAlpha: settings.overlayAlpha
        )
        pauseWebVideos()
    }

    func openHistoryExternally(_ entry: HistoryEntry) {
        if entry.videoUrl.isEmpty {
            toast(L("toast.noVideoUrl", "这条记录还没有视频地址，请先用 App 内播放一次"))
            return
        }
        historyStore.setLastPlayer(key: entry.key, player: "external")
        refreshHistory()
        autoDownloadOnWifi(force: true)
        openExternally(VideoLine(name: entry.episodeName, url: entry.videoUrl))
    }

    func copyHistoryUrl(_ entry: HistoryEntry) {
        if entry.videoUrl.isEmpty {
            toast(L("toast.noVideoUrlShort", "这条记录还没有视频地址"))
            return
        }
        copyToClipboard(entry.videoUrl)
        toast(L("toast.linkCopied", "视频链接已复制"))
    }

    func openWithMedia3(_ line: VideoLine) {
        guard let url = webView.url?.absoluteString, url.contains("/p/") else {
            toast(L("toast.needPlayPage", "请在播放页使用"))
            return
        }
        openWithMedia3At(line, pageUrl: url)
    }

    private func openWithMedia3At(_ line: VideoLine, pageUrl: String) {
        let (key, epKey) = historyTarget(pageUrl)
        let isSeries = key.hasPrefix("series:")
        let storedName = historyStore.load().first { $0.key == key }?.episodes[epKey]?.episodeName
        let displayName: String
        if isSeries {
            let name = storedName ?? ""
            displayName = name.isEmpty ? line.name : name
        } else {
            displayName = line.name
        }
        rememberPlayChoice(
            key: key,
            videoUrl: line.url,
            player: "media3",
            pageUrl: pageUrl,
            episodeId: epKey,
            episodeName: displayName
        )
        let latest = historyStore.load().first { $0.key == key }
        let saved = latest?.episodes[epKey]
        let startMs: Int64
        if let saved, saved.durationMs > 0, saved.positionMs > saved.durationMs - 30_000 {
            startMs = 0
        } else {
            startMs = saved?.positionMs ?? 0
        }
        let entryTitle = latest?.title ?? (pageTitle.isEmpty ? displayName : pageTitle)
        ensureDownload(url: line.url, title: entryTitle, episode: displayName)
        PlayerLauncher.launch(
            url: line.url,
            title: isSeries ? entryTitle : (pageTitle.isEmpty ? displayName : pageTitle),
            episodeName: displayName,
            historyKey: key,
            episodeKey: epKey,
            referer: settings.baseUrl,
            startMs: startMs,
            episodes: playlistForHistoryKey(key),
            titleAlpha: settings.overlayAlpha
        )
        pauseWebVideos()
        autoDownloadOnWifi(force: true)
    }

    private func rememberPlayChoice(
        key: String,
        videoUrl: String,
        player: String,
        pageUrl: String,
        episodeId: String,
        episodeName: String
    ) {
        let epKey = episodeId.isEmpty ? episodeKey(pageUrl) : episodeId
        let entry = historyStore.load().first { $0.key == key }
        let displayName: String
        if key.hasPrefix("series:") {
            let stored = entry?.episodes[epKey]?.episodeName ?? ""
            displayName = stored.isEmpty ? episodeName : stored
        } else {
            displayName = episodeName
        }
        if entry != nil {
            historyStore.updatePage(key: key, url: pageUrl, episodeKey: epKey, episodeName: displayName)
            historyStore.setLastPlayer(key: key, player: player)
            historyStore.setVideoUrl(key: key, videoUrl: videoUrl, episodeKey: epKey)
        } else {
            historyStore.record(HistoryEntry(
                key: key,
                title: pageTitle.isEmpty ? displayName : pageTitle,
                url: pageUrl,
                updatedAt: nowMs(),
                episodeName: displayName,
                episodeKey: epKey,
                videoUrl: videoUrl,
                lastPlayer: player
            ))
        }
        refreshHistory()
    }

    func openExternally(_ line: VideoLine) {
        if PlayerLauncher.launchExternal(url: line.url) {
            pauseWebVideos()
            return
        }
        copyToClipboard(line.url)
        toast(L("toast.noExternalPlayer", "没有找到能播放 m3u8 的应用，链接已复制"))
    }

    func copyLine(_ line: VideoLine) {
        copyToClipboard(line.url)
        toast(L("toast.linkCopied", "视频链接已复制"))
    }

    func removeEpisode(key: String, episodeKey: String) {
        historyStore.removeEpisode(key: key, episodeKey: episodeKey)
        refreshHistory()
    }

    func removeHistory(_ key: String) {
        historyStore.remove(key: key)
        refreshHistory()
        if PlayerLastFrameStore.shared.snapshot?.historyKey == key {
            PlayerLastFrameStore.shared.clear()
        }
    }

    func clearHistory() {
        historyStore.clear()
        refreshHistory()
        PlayerLastFrameStore.shared.clear()
    }

    /// 从搜索页背景点击续播：根据最后退出时的快照打开对应历史条目的当前集。
    func resumeLastPlayback() {
        guard let snapshot = PlayerLastFrameStore.shared.snapshot else { return }
        guard let entry = historyStore.load().first(where: { $0.key == snapshot.historyKey }) else {
            PlayerLastFrameStore.shared.clear()
            return
        }
        if !snapshot.episodeKey.isEmpty, entry.episodes[snapshot.episodeKey] != nil {
            openEpisode(entry, episodeKey: snapshot.episodeKey)
        } else {
            openHistoryWithMedia3(entry)
        }
    }

    // MARK: - 下载

    /// 播放器切集时由 PlayerKit 回调：为新的一集创建下载任务并插队。
    private func prepareEpisodeForPlayback(
        historyKey: String,
        episodeKey: String,
        episodeName: String,
        url: String
    ) {
        if url.isEmpty { return }
        let entry = historyStore.load().first { $0.key == historyKey }
        let title = entry?.title ?? (pageTitle.isEmpty ? episodeName : pageTitle)
        let storedName = entry?.episodes[episodeKey]?.episodeName ?? ""
        let resolvedName = storedName.isEmpty ? episodeName : storedName
        ensureDownload(url: url, title: title, episode: resolvedName)
    }

    func ensureDownload(url: String, title: String, episode: String) {
        if url.isEmpty { return }
        let manager = VideoDownloadManager.shared
        manager.setReferer(settings.baseUrl)
        let id: String
        if let existing = manager.record(for: url) {
            id = existing.id
            if existing.state == "paused" || existing.state == "failed" {
                manager.resume(id: id)
            }
        } else {
            id = manager.enqueue(url: url, title: title, episode: episode)
        }
        manager.focus(id: id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            VideoDownloadManager.shared.focus(id: id)
        }
    }

    func downloadEpisode(entry: HistoryEntry, episodeKey: String) {
        guard let episode = entry.episodes[episodeKey], !episode.videoUrl.isEmpty else {
            toast(L("toast.episodeNoVideo", "这一集还没有视频地址，先播放一次"))
            return
        }
        VideoDownloadManager.shared.setReferer(settings.baseUrl)
        VideoDownloadManager.shared.enqueue(
            url: episode.videoUrl,
            title: entry.title,
            episode: episode.episodeName
        )
        toast(L("toast.downloadAdded", "已加入下载"))
    }

    func downloadLine(_ line: VideoLine) {
        VideoDownloadManager.shared.setReferer(settings.baseUrl)
        VideoDownloadManager.shared.enqueue(
            url: line.url,
            title: pageTitle.isEmpty ? line.name : pageTitle,
            episode: line.name
        )
        toast(L("toast.downloadAdded", "已加入下载"))
    }

    private func needsSourceRepair(
        _ entry: HistoryEntry,
        episodeKey: String,
        episode: EpisodeProgress
    ) -> Bool {
        if entry.seriesId <= 0 || !entry.key.hasPrefix("series:") { return false }
        if isLocallyCompleted(episode.videoUrl) { return false }
        if episode.sourceInvalid { return true }
        if episode.videoUrl.isEmpty { return false }
        if case .failed = VideoDownloadManager.shared.status(for: episode.videoUrl) {
            return true
        }
        return false
    }

    private func repairEpisode(_ request: PlayerRepairRequest) async -> Bool {
        if isOffline { return false }
        guard let entry = historyStore.load().first(where: { $0.key == request.historyKey }),
              entry.seriesId > 0, entry.key.hasPrefix("series:"),
              let episode = entry.episodes[request.episodeKey] else {
            return false
        }
        let query = episode.episodeName.isEmpty ? request.episodeName : episode.episodeName
        if query.isEmpty { return false }
        guard let pick = await SiteMovieSearcher.pick(baseUrl: settings.baseUrl, [query]) else {
            return false
        }
        let candidate = pick.candidate
        guard pick.playable, let videoUrl = pick.videoUrl else {
            historyStore.setEpisodeInvalid(key: entry.key, episodeKey: request.episodeKey, invalid: true)
            refreshHistory()
            return false
        }
        let oldUrl = episode.videoUrl
        let sameSource = videoUrl == oldUrl && candidate.videoId == request.episodeKey
        if !sameSource {
            historyStore.replaceEpisodeSource(
                key: entry.key,
                oldEpisodeKey: request.episodeKey,
                newEpisodeKey: candidate.videoId,
                pageUrl: candidate.pageUrl,
                videoUrl: videoUrl,
                episodeName: episode.episodeName.isEmpty ? candidate.title : episode.episodeName,
                order: episode.order,
                qualityRank: candidate.qualityRank,
                invalid: false
            )
        } else {
            historyStore.setEpisodeInvalid(key: entry.key, episodeKey: request.episodeKey, invalid: false)
        }
        if !oldUrl.isEmpty {
            VideoDownloadManager.shared.remove(id: VideoDownloadManager.idFor(oldUrl))
        }
        VideoDownloadManager.shared.setReferer(settings.baseUrl)
        let title = entry.title
        let epName = episode.episodeName.isEmpty ? candidate.title : episode.episodeName
        let newId = VideoDownloadManager.shared.enqueue(url: videoUrl, title: title, episode: epName)
        VideoDownloadManager.shared.focus(id: newId)
        refreshHistory()

        guard let latest = historyStore.load().first(where: { $0.key == entry.key }),
              let newEpisode = latest.episodes[candidate.videoId] else {
            return true
        }
        PlayerLauncher.launch(
            url: videoUrl,
            title: latest.title,
            episodeName: newEpisode.episodeName,
            historyKey: latest.key,
            episodeKey: candidate.videoId,
            referer: settings.baseUrl,
            startMs: newEpisode.positionMs,
            episodes: episodeList(latest),
            titleAlpha: settings.overlayAlpha
        )
        return true
    }

    func autoDownloadOnWifi(force: Bool = false) {
        if !playerPreferences.autoDownloadOnWifi { return }
        if playerPreferences.defaultPlayer == .web { return }
        if !network.isWifi { return }
        let now = nowMs()
        if !force && now - lastAutoDownloadAt < 5_000 { return }
        lastAutoDownloadAt = now
        let entries = historyStore.load()
        if entries.isEmpty { return }
        let manager = VideoDownloadManager.shared
        manager.setReferer(settings.baseUrl)
        let existing = manager.ids()
        for entry in entries {
            let episodes: [(key: String, value: EpisodeProgress)]
            if entry.seriesId > 0 {
                episodes = entry.episodes.sorted { $0.value.order < $1.value.order }.map { ($0.key, $0.value) }
            } else {
                episodes = entry.episodes.sorted {
                    episodeOrder($0.key, $0.value) < episodeOrder($1.key, $1.value)
                }.map { ($0.key, $0.value) }
            }
            guard let currentIndex = episodes.firstIndex(where: { $0.key == entry.episodeKey }) else { continue }
            var targets = [episodes[currentIndex]]
            if currentIndex + 1 < episodes.count {
                targets.append(episodes[currentIndex + 1])
            }
            for item in targets {
                if item.value.videoUrl.isEmpty { continue }
                let id = VideoDownloadManager.idFor(item.value.videoUrl)
                if existing.contains(id) { continue }
                manager.enqueue(
                    url: item.value.videoUrl,
                    title: entry.title,
                    episode: item.value.episodeName
                )
            }
        }
    }

    private func episodeOrder(_ episodeKey: String, _ episode: EpisodeProgress) -> Int64 {
        if let range = episode.episodeName.range(of: "\\d+", options: .regularExpression),
           let number = Int64(episode.episodeName[range]) {
            return number
        }
        return Int64(episodeKey) ?? Int64.max
    }

    private func episodeList(_ entry: HistoryEntry) -> [PlayerEpisode] {
        let items: [(key: String, value: EpisodeProgress)]
        if entry.seriesId > 0 && entry.key.hasPrefix("series:") {
            items = entry.episodes.sorted { $0.value.order < $1.value.order }.map { ($0.key, $0.value) }
        } else {
            items = entry.episodes.sorted {
                episodeOrder($0.key, $0.value) < episodeOrder($1.key, $1.value)
            }.map { ($0.key, $0.value) }
        }
        return items.compactMap { key, episode in
            if episode.videoUrl.isEmpty { return nil }
            return PlayerEpisode(
                key: key,
                name: episode.episodeName,
                url: episode.videoUrl,
                historyKey: entry.key
            )
        }
    }

    private func playlistForHistoryKey(_ key: String) -> [PlayerEpisode] {
        guard let entry = historyStore.load().first(where: { $0.key == key }) else { return [] }
        return episodeList(entry)
    }

    // MARK: - 系列电影

    private func identifySeries(key: String, title: String) {
        if isOffline { return }
        if title.isEmpty { return }
        guard let existing = historyStore.load().first(where: { $0.key == key }) else { return }
        if existing.seriesId > 0 { return }
        if !identifiedSeries.insert(key).inserted { return }
        let base = settings.baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let apiKey = settings.tmdbApiKey
        let cacheDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("WebFilm", isDirectory: true)
        Task {
            guard !apiKey.isEmpty else { return }
            let resolver = SeriesResolver(apiKey: apiKey, cacheDirectory: cacheDir)
            guard let series = await resolver.resolve(title: title) else { return }
            var members: [SeriesMemberSeed] = []
            var watchedTargetVideoId = ""
            let watchedTitle = normalizeSeriesTitle(title)
            for (index, movie) in series.movies.enumerated() {
                guard let pick = await SiteMovieSearcher.pick(
                    baseUrl: base,
                    [movie.title, movie.originalTitle]
                ) else { continue }
                let candidate = pick.candidate
                members.append(SeriesMemberSeed(
                    videoId: candidate.videoId,
                    sid: candidate.sid,
                    title: movie.title.isEmpty ? candidate.title : movie.title,
                    order: index,
                    pageUrl: candidate.pageUrl,
                    qualityRank: candidate.qualityRank,
                    invalid: !pick.playable,
                    videoUrl: pick.videoUrl ?? ""
                ))
                if !watchedTitle.isEmpty &&
                    (normalizeSeriesTitle(movie.title) == watchedTitle ||
                        normalizeSeriesTitle(movie.originalTitle) == watchedTitle) {
                    watchedTargetVideoId = candidate.videoId
                }
            }
            if members.isEmpty {
                historyStore.setSeries(key: key, seriesId: series.tmdbId, seriesName: series.name)
                refreshHistory()
                return
            }
            let seriesKey = historyStore.upsertSeriesEntry(
                seriesId: series.tmdbId,
                seriesName: series.name,
                members: members,
                watchedKey: key,
                watchedTargetVideoId: watchedTargetVideoId
            )
            refreshHistory()

            for member in members where !member.invalid && member.videoUrl.isEmpty {
                if let videoUrl = await PlayPageResolver.resolve(
                    baseUrl: base,
                    videoId: member.videoId,
                    sid: member.sid
                ) {
                    historyStore.fillVideoUrl(key: seriesKey, videoUrl: videoUrl, episodeKey: member.videoId)
                    refreshHistory()
                }
            }
            autoDownloadOnWifi(force: true)
        }
    }

    private func normalizeSeriesTitle(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "[\\s:：·\\-—_\\[\\]【】()（）]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - WKScriptMessageHandler

extension BrowserController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "webfilm", let body = message.body as? [String: Any] else { return }
        if Thread.isMainThread {
            handleMessage(body)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.handleMessage(body)
            }
        }
    }
}

// MARK: - WKNavigationDelegate

extension BrowserController: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" {
            decisionHandler(.allow)
            return
        }
        if scheme != "http" && scheme != "https" {
            decisionHandler(.cancel)
            return
        }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? false
        if isMainFrame {
            let host = url.host?.lowercased() ?? ""
            if !isAllowedHost(host) {
                toast(L("toast.blockedExternal", "已拦截站外跳转"))
                decisionHandler(.cancel)
                return
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        progress = 0
        let playing = webView.url?.absoluteString.contains("/p/") == true
        isPlayingPage = playing
        if !playing {
            lines = []
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        let url = webView.url?.absoluteString ?? ""
        if !url.isEmpty {
            evaluate(PageInjector.injectCssJs)
            if playerPreferences.defaultPlayer != .web {
                evaluate(PageInjector.disableWebPlayerJs)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url?.absoluteString, !url.isEmpty else { return }
        if url.hasPrefix("http://") || url.hasPrefix("https://") {
            hasLoadedAnyPage = true
            didEnterOfflineMode = false
        }
        evaluate(PageInjector.injectJs)
        if playerPreferences.defaultPlayer != .web {
            evaluate(PageInjector.disableWebPlayerJs)
        }
        evaluate(PageInjector.hookPlayJs)
        applyContentBottomInset()

        let playing = url.contains("/p/")
        isPlayingPage = playing
        if !playing {
            lines = []
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.extractNav()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.extractNav()
            }
        } else {
            evaluate(PageInjector.trackProgressJs)
            let (key, epKey) = historyTarget(url)
            if let saved = historyStore.load().first(where: { $0.key == key })?.episodes[epKey] {
                let nearEnd = saved.durationMs > 0 && saved.positionMs > saved.durationMs - 30_000
                if !nearEnd && saved.positionMs > 10_000 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        guard let self, let current = self.webView.url?.absoluteString else { return }
                        let target = self.historyTarget(current)
                        if target.0 == key && target.1 == epKey {
                            self.evaluate(PageInjector.seekScript(positionMs: saved.positionMs))
                        }
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                self?.extractFromPage(expectedUrl: url)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.extractFromPage(expectedUrl: url)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationError(error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        handleNavigationError(error)
    }

    private func handleNavigationError(_ error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        let offlineCodes: Set<Int> = [
            NSURLErrorNotConnectedToInternet,
            NSURLErrorNetworkConnectionLost,
            NSURLErrorCannotFindHost,
            NSURLErrorDNSLookupFailed,
            NSURLErrorTimedOut,
            NSURLErrorCannotConnectToHost,
        ]
        let networkFailure = ns.domain == NSURLErrorDomain && offlineCodes.contains(ns.code)
        if isOffline || (networkFailure && !hasLoadedAnyPage) {
            if networkFailure && !hasLoadedAnyPage { isOffline = true }
            enterOfflineMode()
            return
        }
        toast(LF("toast.loadFailed", "页面加载失败：%1$@", error.localizedDescription))
    }
}

// MARK: - WKUIDelegate

extension BrowserController: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        toast(L("toast.blockedPopup", "已拦截弹出窗口"))
        return nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        completionHandler(nil)
    }
}

// MARK: - WKDownloadDelegate

extension BrowserController: WKDownloadDelegate {
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        completionHandler(nil)
        toast(L("toast.downloadBlocked", "已阻止下载文件"))
    }
}

// MARK: - PlayerProgressListener

extension BrowserController: @preconcurrency PlayerProgressListener {
    func onProgress(
        key: String,
        episodeKey: String,
        episodeName: String,
        positionMs: Int64,
        durationMs: Int64
    ) {
        historyStore.updateProgress(
            key: key,
            episodeKey: episodeKey,
            episodeName: episodeName,
            positionMs: positionMs,
            durationMs: durationMs
        )
        refreshHistory()
    }

    func onLastPlayerChanged(key: String, player: PlayerType) {
        historyStore.setLastPlayer(key: key, player: player.storedName)
        refreshHistory()
    }

    func onVideoUrl(key: String, videoUrl: String, episodeKey: String) {
        historyStore.setVideoUrl(key: key, videoUrl: videoUrl, episodeKey: episodeKey)
        refreshHistory()
    }

    func onEpisodeChanged(key: String, episodeKey: String, episodeName: String) {
        historyStore.setCurrentEpisode(key: key, episodeKey: episodeKey, episodeName: episodeName)
        refreshHistory()
        autoDownloadOnWifi(force: true)
    }
}
