import AppKit
import Combine
import PlayerKit
import MovieDb

/// 应用核心：原生站点浏览、栏目、历史、播放器/下载联动等全部业务状态。
@MainActor
final class BrowserController: NSObject, ObservableObject {
    static let shared = BrowserController()

    let settings: SettingsStore
    let historyStore: HistoryStore
    let playerPreferences = PlayerPreferences.shared
    let network = NetworkMonitor()

    @Published var history: [HistoryEntry] = []
    @Published var navItems: [NavItem] = []
    @Published var navReady = false
    @Published var overlayAlpha: Float = 0.82
    @Published var loadingGlassOpacity: Float = 0.55
    @Published var navOrder: [String] = []
    @Published var navSelected: Set<String> = []
    @Published var navSelectionTouched = false
    @Published var pageTitle = ""
    @Published var isOffline = false

    // 原生浏览状态
    @Published var route: SiteRoute = .home
    @Published var cards: [SiteVideoCard] = []
    @Published var cardsLoading = false
    @Published var cardsError: String?
    @Published var nextPagePath: String?
    @Published var cardsLoadingMore = false
    @Published var detail: SiteDetail?
    @Published var detailLoading = false
    @Published var detailError: String?
    @Published var isPlayingPage = false
    @Published var lines: [VideoLine] = []
    @Published var canGoBack = false
    /// 当前详情页对应的完整历史记录（包括已隐藏条目），用于在选集上显示观看进度。
    @Published var detailWatch: HistoryEntry?
    /// 保留当前页面并在上方显示毛玻璃加载层，等新数据准备好后再切换。
    @Published var isPageLoading = false

    // 主界面 UI 状态
    @Published var selectedPath = "/index.html"
    /// 底栏当前应高亮的栏目路径；搜索页、「我的」页以及从它们进入的详情页为 nil。
    @Published var activeNavPath: String? = nil
    @Published var showMine = false
    @Published var searchResult = false
    @Published var toastMessage: String?
    @Published var searchHomeKeyword = ""
    @Published var topBarKeyword = ""

    let maxNavTabs = 8

    private var lastAutoDownloadAt: Int64 = 0
    private var identifiedSeries: Set<String> = []
    private var networkCancellable: AnyCancellable?
    private var didEnterOfflineMode = false
    private var toastWorkItem: DispatchWorkItem?
    private var navTimeoutWorkItem: DispatchWorkItem?
    /// 返回栈条目：普通页面返回时按路由重新加载；从「我的」页发起的搜索返回时恢复搜索前快照。
    private enum BackEntry {
        case page(SiteRoute, navPath: String?)
        case mine(PageSnapshot)
    }

    /// 进入「我的」页发起搜索前的页面状态，返回「我的」时恢复，避免底层残留搜索页或重新请求首页。
    private struct PageSnapshot {
        let route: SiteRoute
        let pageTitle: String
        let cards: [SiteVideoCard]
        let cardsError: String?
        let nextPagePath: String?
        let detail: SiteDetail?
        let detailWatch: HistoryEntry?
        let detailError: String?
        let isPlayingPage: Bool
        let lines: [VideoLine]
        let selectedPath: String
        let activeNavPath: String?
        let searchHomeKeyword: String
        let searchResult: Bool
    }

    private var backStack: [BackEntry] = []
    private var loadTask: Task<Void, Never>?
    private var loadToken = UUID()

    private override init() {
        let settings = SettingsStore()
        self.settings = settings
        self.historyStore = HistoryStore()
        self.overlayAlpha = settings.overlayAlpha
        super.init()

        history = historyStore.visibleEntries()
        overlayAlpha = settings.overlayAlpha
        loadingGlassOpacity = settings.loadingGlassOpacity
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
                if self.isOffline && self.cards.isEmpty && self.detail == nil {
                    self.enterOfflineMode()
                }
            }

        if navReady {
            normalizeNavConfig()
            selectedPath = orderedNavItems().first { navSelected.contains($0.path) }?.path ?? "/index.html"
        }
        scheduleNavTimeout()
        if let start = orderedNavItems().first(where: { navSelected.contains($0.path) }) {
            selectedPath = start.path
            loadCategory(path: start.path, title: start.label, push: false)
        } else {
            route = .home
        }
        Task { [weak self] in await self?.refreshNavFromSite() }
        HistorySyncService.shared.attach(controller: self)
    }

    // MARK: - 原生路由与加载

    private func refreshNavFromSite() async {
        let items = await SiteClient.navItems(baseUrl: settings.baseUrl)
        guard !items.isEmpty else { return }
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
        if route == .home, let start = orderedNavItems().first(where: { navSelected.contains($0.path) }) {
            selectedPath = start.path
            loadCategory(path: start.path, title: start.label, push: false)
        }
    }

    func tabUrl(_ path: String) -> String {
        settings.baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path
    }

    func showSearchHome() {
        showMine = false
        activeNavPath = nil
        searchResult = false
        backStack.removeAll()
        loadTask?.cancel()
        isPageLoading = false
        cards = []
        cardsError = nil
        cardsLoading = false
        nextPagePath = nil
        cardsLoadingMore = false
        detail = nil
        detailWatch = nil
        detailError = nil
        detailLoading = false
        lines = []
        isPlayingPage = false
        pageTitle = ""
        route = .home
        updateBackState()
    }

    func loadCategory(path: String, title: String, push: Bool = true) {
        searchResult = false
        loadCards(
            target: .category(path: path, title: title),
            title: title,
            push: push,
            selectedPath: path
        ) { [settings] in
            await SiteClient.categoryPage(baseUrl: settings.baseUrl, path: path)
        }
    }

    private func loadCards(
        target: SiteRoute,
        title: String,
        push: Bool,
        selectedPath: String? = nil,
        returnToMine: Bool = false,
        fetch: @escaping () async -> (cards: [SiteVideoCard], nextPath: String?)
    ) {
        loadTask?.cancel()
        let token = UUID()
        loadToken = token
        isPageLoading = true
        cardsLoading = false
        cardsLoadingMore = false
        loadTask = Task { [weak self] in
            let result = await fetch()
            guard let self, !Task.isCancelled, self.loadToken == token else { return }
            if push {
                if returnToMine {
                    // 在覆盖页面状态之前保存搜索前的页面，返回「我的」时恢复。
                    let snapshot = self.capturePageSnapshot()
                    self.backStack.append(.mine(snapshot))
                } else if self.route != target {
                    self.backStack.append(.page(self.route, navPath: self.currentNavPath()))
                }
            }
            self.showMine = false
            self.route = target
            self.pageTitle = title
            if let selectedPath {
                self.selectedPath = selectedPath
                self.activeNavPath = selectedPath
            } else if case .search = target {
                self.activeNavPath = nil
            }
            self.detailWatch = nil
            self.detail = nil
            self.detailError = nil
            self.detailLoading = false
            self.isPlayingPage = false
            self.lines = []
            self.nextPagePath = result.nextPath
            if result.cards.isEmpty {
                self.cards = []
                self.cardsError = L("site.empty", "没有找到内容，请稍后重试")
            } else {
                self.cards = result.cards
                self.cardsError = nil
            }
            self.cardsLoading = false
            self.isPageLoading = false
            self.updateBackState()
            // 首屏完成后后台预取下一页
            if result.nextPath != nil {
                self.prefetchNextPage()
            }
        }
    }

    /// 自动预加载下一页（提前取数据并追加，不显示“加载更多”按钮）。
    func prefetchNextPage() {
        guard let path = nextPagePath, !cardsLoadingMore, !cardsLoading else { return }
        cardsLoadingMore = true
        let token = loadToken
        Task { [weak self] in
            guard let self else { return }
            let page = await SiteClient.categoryPage(baseUrl: self.settings.baseUrl, path: path)
            guard !Task.isCancelled, self.loadToken == token else { return }
            self.cardsLoadingMore = false
            self.nextPagePath = page.nextPath
            var seen = Set(self.cards.map { $0.id })
            for card in page.cards where seen.insert(card.id).inserted {
                self.cards.append(card)
            }
        }
    }

    func search(keyword: String) {
        startSearch(keyword: keyword, push: true)
    }

    private func startSearch(keyword: String, push: Bool) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let returnToMine = push && showMine
        searchHomeKeyword = trimmed
        loadCards(
            target: .search(keyword: trimmed),
            title: LF("search.resultTitle", "搜索：%1$@", trimmed),
            push: push,
            returnToMine: returnToMine
        ) { [settings] in
            let cards = await SiteClient.search(baseUrl: settings.baseUrl, keyword: trimmed)
            return (cards, nil)
        }
    }

    func reload() {
        switch route {
        case .category(let path, let title):
            loadCategory(path: path, title: title, push: false)
        case .search(let keyword):
            search(keyword: keyword)
        case .detail(let card):
            loadDetail(card: card, push: false)
        case .home:
            Task { [weak self] in await self?.refreshNavFromSite() }
        }
    }

    func goBack() -> Bool {
        guard let entry = backStack.popLast() else { return false }
        switch entry {
        case .mine(let snapshot):
            restorePageSnapshot(snapshot)
            showMine = true
            updateBackState()
            return true
        case .page(let previous, let navPath):
            switch previous {
            case .home:
                showSearchHome()
                activeNavPath = navPath
            case .category(let path, let title):
                loadCategory(path: path, title: title, push: false)
            case .search(let keyword):
                startSearch(keyword: keyword, push: false)
            case .detail(let card):
                activeNavPath = navPath
                loadDetail(card: card, push: false)
            }
            return true
        }
    }

    func handleBack() {
        if isPageLoading {
            cancelPendingLoad()
            return
        }
        if showMine {
            showMine = false
            return
        }
        _ = goBack()
    }

    /// 取消进行中的页面加载，并让晚到的结果失效。
    private func cancelPendingLoad() {
        loadTask?.cancel()
        loadTask = nil
        loadToken = UUID()
        isPageLoading = false
        cardsLoading = false
        cardsLoadingMore = false
        detailLoading = false
    }

    /// 进入「我的」页：取消未完成的页面加载，避免遮罩残留或晚到结果把页面切走。
    func openMine() {
        cancelPendingLoad()
        showMine = true
    }

    private func capturePageSnapshot() -> PageSnapshot {
        PageSnapshot(
            route: route,
            pageTitle: pageTitle,
            cards: cards,
            cardsError: cardsError,
            nextPagePath: nextPagePath,
            detail: detail,
            detailWatch: detailWatch,
            detailError: detailError,
            isPlayingPage: isPlayingPage,
            lines: lines,
            selectedPath: selectedPath,
            activeNavPath: activeNavPath,
            searchHomeKeyword: searchHomeKeyword,
            searchResult: searchResult
        )
    }

    private func restorePageSnapshot(_ snapshot: PageSnapshot) {
        route = snapshot.route
        pageTitle = snapshot.pageTitle
        cards = snapshot.cards
        cardsError = snapshot.cardsError
        nextPagePath = snapshot.nextPagePath
        detail = snapshot.detail
        detailWatch = snapshot.detailWatch
        detailError = snapshot.detailError
        isPlayingPage = snapshot.isPlayingPage
        lines = snapshot.lines
        selectedPath = snapshot.selectedPath
        activeNavPath = snapshot.activeNavPath
        searchHomeKeyword = snapshot.searchHomeKeyword
        searchResult = snapshot.searchResult
        cardsLoading = false
        cardsLoadingMore = false
        detailLoading = false
        isPageLoading = false
    }

    private func updateBackState() {
        canGoBack = !backStack.isEmpty
    }

    func openDetail(_ card: SiteVideoCard) {
        let navPath = currentNavPath()
        showMine = false
        searchResult = false
        loadDetail(card: card, push: true, sourceNavPath: navPath)
    }

    /// 当前路由/来源对应的底栏高亮栏目；搜索页、「我的」页及从它们进入的详情页返回 nil。
    private func currentNavPath() -> String? {
        if showMine { return nil }
        switch route {
        case .category(let path, _):
            return path
        case .search, .home:
            return nil
        case .detail:
            return activeNavPath
        }
    }

    func openDetailFromURL(_ url: String, title: String = "") {
        guard let videoId = url.firstMatch("/p/(\\d+)")?[1] else { return }
        let sid = url.firstMatch("/p/\\d+/(\\d+)")?[1] ?? "0"
        let card = SiteVideoCard(
            videoId: videoId,
            sid: sid,
            title: title.isEmpty ? pageTitle : title,
            posterUrl: nil,
            quality: "",
            baseUrl: settings.baseUrl
        )
        openDetail(card)
    }

    private func loadDetail(card: SiteVideoCard, push: Bool, sourceNavPath: String? = nil) {
        loadTask?.cancel()
        let token = UUID()
        loadToken = token
        isPageLoading = true
        detailLoading = false
        detailError = nil
        loadTask = Task { [weak self] in
            let parsed = await SiteClient.detail(card: card, baseUrl: self?.settings.baseUrl ?? SettingsStore.defaultBaseUrl)
            guard let self, !Task.isCancelled, self.loadToken == token else { return }
            let target = SiteRoute.detail(card: card)
            if push {
                if self.route != target {
                    self.backStack.append(.page(self.route, navPath: sourceNavPath))
                }
                self.activeNavPath = sourceNavPath
            }
            self.route = target
            self.pageTitle = card.title
            self.isPlayingPage = true
            self.detailLoading = false
            self.isPageLoading = false
            guard let parsed else {
                self.detail = nil
                self.detailWatch = nil
                self.detailError = L("site.detailFailed", "详情加载失败，请稍后重试")
                self.lines = []
                self.updateBackState()
                return
            }
            self.detail = parsed
            self.pageTitle = parsed.title
            self.lines = parsed.lines
            self.detailError = nil
            self.refreshDetailWatch()
            self.updateBackState()
        }
    }

    func changeBaseUrl(_ baseUrl: String) {
        settings.baseUrl = baseUrl
        settings.clearNav()
        navTimeoutWorkItem?.cancel()
        navItems = fallbackNav()
        navOrder = []
        navSelected = []
        navSelectionTouched = false
        settings.navSelectionTouched = false
        navReady = false
        selectedPath = "/index.html"
        showSearchHome()
        scheduleNavTimeout()
        Task { [weak self] in await self?.refreshNavFromSite() }
    }

    func selectTab(path: String) {
        if let item = orderedNavItems().first(where: { $0.path == path }) {
            backStack.removeAll()
            loadCategory(path: path, title: item.label, push: false)
        }
    }

    func returnToWebHome() {
        showMine = false
        if let first = bottomNavItems().first {
            selectTab(path: first.path)
        } else {
            showSearchHome()
        }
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
        openMine()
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

    // MARK: - 导航/栏目配置

    private func scheduleNavTimeout() {
        navTimeoutWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if !self.navReady {
                if self.navItems.isEmpty { self.navItems = self.fallbackNav() }
                self.navReady = true
                self.normalizeNavConfig()
                if case .home = self.route,
                   let start = self.orderedNavItems().first(where: { self.navSelected.contains($0.path) }) {
                    self.selectedPath = start.path
                    self.loadCategory(path: start.path, title: start.label, push: false)
                }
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
        if items.isEmpty { return }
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
                loadCategory(path: first.path, title: first.label, push: false)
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
        history = historyStore.visibleEntries()
        refreshDetailWatch()
    }

    private func refreshDetailWatch() {
        guard case .detail(let card) = route else {
            detailWatch = nil
            return
        }
        let key = historyTarget(card.pageUrl).0
        detailWatch = historyStore.load().first { $0.key == key }
    }

    func detailProgress(for line: VideoLine) -> EpisodeProgress? {
        guard let entry = detailWatch else { return nil }
        if !line.id.isEmpty, let progress = entry.episodes[line.id] { return progress }
        if !line.name.isEmpty,
           let progress = entry.episodes.values.first(where: { $0.episodeName == line.name }) {
            return progress
        }
        return nil
    }

    func detailIsLastWatched(_ line: VideoLine) -> Bool {
        guard let entry = detailWatch else { return false }
        if !line.id.isEmpty && entry.episodeKey == line.id { return true }
        if let progress = detailProgress(for: line), progress.updatedAt > 0,
           progress.episodeName == line.name,
           entry.episodes[entry.episodeKey]?.episodeName == line.name {
            return true
        }
        return false
    }

    func detailResumeLine(_ lines: [VideoLine]) -> VideoLine? {
        guard !lines.isEmpty else { return nil }
        if let entry = detailWatch, !entry.episodeKey.isEmpty {
            if let line = lines.first(where: { $0.id == entry.episodeKey }) { return line }
            if let name = entry.episodes[entry.episodeKey]?.episodeName,
               let line = lines.first(where: { $0.name == name }) { return line }
        }
        return lines.first(where: { $0.current }) ?? lines.first
    }

    func detailHasProgress(_ line: VideoLine) -> Bool {
        guard let progress = detailProgress(for: line) else { return false }
        return progress.positionMs > 0 || progress.durationMs > 0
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
        if effectiveVideoUrl(latest).isEmpty {
            if !latest.url.isEmpty { openDetailFromURL(latest.url, title: latest.title) }
            return
        }
        openHistoryWithMedia3(latest)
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
        } else if !episode.url.isEmpty {
            openDetailFromURL(episode.url, title: latest.title)
        }
    }

    func openHistoryWithMedia3(_ entry: HistoryEntry) {
        let videoUrl = effectiveVideoUrl(entry)
        if videoUrl.isEmpty {
            toast(L("toast.noVideoUrl", "这条记录还没有视频地址，请先播放一次"))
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
    }

    func copyHistoryUrl(_ entry: HistoryEntry) {
        if entry.videoUrl.isEmpty {
            toast(L("toast.noVideoUrlShort", "这条记录还没有视频地址"))
            return
        }
        copyToClipboard(entry.videoUrl)
        toast(L("toast.linkCopied", "视频链接已复制"))
    }

    private func episodePageUrl(videoId: String, sid: String, line: VideoLine) -> String {
        let root = settings.baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let episodeId = line.id.isEmpty ? "0" : line.id
        return "\(root)/p/\(videoId)/\(sid)/\(episodeId)"
    }

    func playLine(_ line: VideoLine) {
        guard let detail else {
            toast(L("toast.needPlayPage", "请先打开影片详情"))
            return
        }
        let pageUrl = episodePageUrl(videoId: detail.videoId, sid: detail.sid, line: line)
        openWithMedia3At(line, pageUrl: pageUrl)
    }

    func openWithMedia3(_ line: VideoLine) {
        playLine(line)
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
            pageUrl: pageUrl,
            episodeId: epKey,
            episodeName: displayName
        )
        // 只有真正开始播放时才预填整部剧的选集，单纯浏览详情不写历史。
        if let detail, historyTarget(detail.pageUrl).0 == key {
            seedEpisodes(key: key, pageUrl: detail.pageUrl, lines: detail.lines)
            refreshHistory()
            if !isSeries {
                identifySeries(key: key, title: detail.title)
            }
        }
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
        autoDownloadOnWifi(force: true)
    }

    private func rememberPlayChoice(
        key: String,
        videoUrl: String,
        pageUrl: String,
        episodeId: String,
        episodeName: String
    ) {
        let epKey = episodeId.isEmpty ? episodeKey(pageUrl) : episodeId
        historyStore.unhide(key: key)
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
            historyStore.setLastPlayer(key: key, player: "media3")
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
                lastPlayer: "media3"
            ))
        }
        refreshHistory()
    }

    func removeEpisode(key: String, episodeKey: String) {
        historyStore.removeEpisode(key: key, episodeKey: episodeKey)
        refreshHistory()
    }

    private func deleteLocalVideos(for entry: HistoryEntry) {
        var urls = Set<String>()
        if !entry.videoUrl.isEmpty { urls.insert(entry.videoUrl) }
        for episode in entry.episodes.values {
            if !episode.videoUrl.isEmpty { urls.insert(episode.videoUrl) }
            for source in episode.sources where !source.videoUrl.isEmpty {
                urls.insert(source.videoUrl)
            }
        }
        for url in urls {
            VideoDownloadManager.shared.remove(id: VideoDownloadManager.idFor(url))
        }
    }

    /// 删除历史：删除本地视频文件并隐藏记录，保留观看进度供详情页继续展示。
    func removeHistory(_ key: String) {
        if let entry = historyStore.load().first(where: { $0.key == key }) {
            deleteLocalVideos(for: entry)
        }
        historyStore.hide(key: key)
        if PlayerLastFrameStore.shared.snapshot?.historyKey == key {
            PlayerLastFrameStore.shared.clear()
        }
        refreshHistory()
    }

    /// 清空历史：删除本地视频文件并隐藏全部记录，保留观看进度。
    func clearHistory() {
        VideoDownloadManager.shared.clearAll()
        historyStore.hideAll()
        PlayerLastFrameStore.shared.clear()
        refreshHistory()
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
        if !network.isWifi { return }
        let now = nowMs()
        if !force && now - lastAutoDownloadAt < 5_000 { return }
        lastAutoDownloadAt = now
        let entries = historyStore.visibleEntries()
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

// MARK: - PlayerProgressListener

extension BrowserController: @preconcurrency PlayerProgressListener {
    func onProgress(
        key: String,
        episodeKey: String,
        episodeName: String,
        positionMs: Int64,
        durationMs: Int64
    ) {
        historyStore.unhide(key: key)
        historyStore.updateProgress(
            key: key,
            episodeKey: episodeKey,
            episodeName: episodeName,
            positionMs: positionMs,
            durationMs: durationMs
        )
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
