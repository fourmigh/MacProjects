import SwiftUI
import AppKit
import WebKit
import PlayerKit
import LayoutKit
import GestureKit

struct WebViewContainer: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView {
        webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct ContentView: View {
    @ObservedObject var controller = BrowserController.shared
    @ObservedObject var prefs = PlayerPreferences.shared
    @ObservedObject var playerHost = PlayerHost.shared
    @ObservedObject var layout = LayoutMetrics.shared

    private var bottomItems: [NavItem] { controller.bottomNavItems() }
    private var navEmpty: Bool { controller.navReady && bottomItems.isEmpty }
    private var showSearchHome: Bool { navEmpty && !controller.searchResult }
    private var bottomInset: CGFloat {
        controller.navReady ? layout.bottomBarHeight + layout.spacing(6) : 0
    }

    private var currentLabel: String {
        if let item = bottomItems.first(where: { $0.path == controller.selectedPath }) {
            return item.label
        }
        return bottomItems.first?.label ?? L("nav.home", "首页")
    }

    var body: some View {
        GeometryReader { geo in
            playerRoot
                .onAppear { layout.update(windowSize: geo.size) }
                .onChange(of: geo.size) { newSize in
                    layout.update(windowSize: newSize)
                }
        }
        .preferredColorScheme(.dark)
        .windowThreeFingerGestures(
            isEnabled: playerHost.session == nil,
            isActionEnabled: { action in
                switch action {
                case .minimizeWindow:
                    return prefs.gestureMinimizeWindowEnabled
                case .closeWindow:
                    return prefs.gestureCloseWindowEnabled
                case .enterFullScreen, .exitFullScreen:
                    return false
                }
            }
        )
        .onExitCommand {
            if playerHost.session != nil {
                playerHost.close()
            }
        }
        .accentColor(Color(argb: prefs.accentColor))
        .onAppear {
            controller.refreshUserScripts()
            controller.setContentBottomInset(bottomInset)
        }
        .onChange(of: controller.navReady) { _ in
            controller.setContentBottomInset(bottomInset)
        }
        .onChange(of: layout.bottomBarHeight) { _ in
            controller.setContentBottomInset(bottomInset)
        }
        .sheet(isPresented: Binding(
            get: { controller.showSearchDialog },
            set: { if !$0 { controller.showSearchDialog = false } }
        )) {
            SearchDialogView(controller: controller)
        }
        .sheet(isPresented: Binding(
            get: { controller.showLines },
            set: { if !$0 { controller.showLines = false } }
        )) {
            LinesSheetView(controller: controller)
        }
    }

    private var playerRoot: some View {
        ZStack {
            Color(red: 0.055, green: 0.055, blue: 0.07)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                if controller.progress >= 1 && controller.progress < 100 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Color.white.opacity(0.08)
                            Color(argb: prefs.accentColor)
                                .frame(width: geo.size.width * CGFloat(controller.progress) / 100)
                        }
                    }
                    .frame(height: max(2, layout.size(2)))
                }

                ZStack(alignment: .bottom) {
                    WebViewContainer(webView: controller.webView)
                        .opacity(controller.showMine || showSearchHome ? 0 : 1)
                        .allowsHitTesting(!(controller.showMine || showSearchHome))

                    if showSearchHome {
                        SearchHomeView(controller: controller)
                            .padding(.bottom, bottomInset)
                    }

                    if controller.showMine {
                        MineView(controller: controller)
                            .padding(.bottom, bottomInset)
                    }

                    if controller.navReady {
                        bottomBar
                    }

                    if let toast = controller.toastMessage {
                        Text(toast)
                            .layoutFont(.callout)
                            .foregroundStyle(.white)
                            .padding(.horizontal, layout.padding(14))
                            .padding(.vertical, layout.padding(8))
                            .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: layout.radius(8)))
                            .padding(.horizontal, layout.padding(24))
                            .padding(.bottom, (controller.navReady ? max(0, layout.bottomBarHeight - 4) : 0) + layout.spacing(18))
                            .transition(.opacity)
                    }
                }
            }

            if let session = playerHost.session {
                PlayerView(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: layout.spacing(10)) {
            if !controller.showMine && !showSearchHome {
                Button {
                    controller.handleBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: layout.size(15), weight: .medium))
                        .frame(width: layout.size(28), height: layout.size(28))
                }
                .buttonStyle(.plain)
                .help(L("topbar.back", "返回"))
            }
            Text(titleText)
                .font(.system(size: layout.font(.headline), weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: layout.spacing(12))
            if !controller.showMine && !showSearchHome {
                Button {
                    controller.searchDialogKeyword = ""
                    controller.showSearchDialog = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: layout.size(15)))
                        .frame(width: layout.size(28), height: layout.size(28))
                }
                .buttonStyle(.plain)
                .help(L("topbar.search", "搜索"))

                Button {
                    controller.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: layout.size(15)))
                        .frame(width: layout.size(28), height: layout.size(28))
                }
                .buttonStyle(.plain)
                .help(L("topbar.reload", "刷新"))

                if controller.isPlayingPage {
                    Button {
                        if controller.lines.isEmpty {
                            controller.toast(L("toast.noLines", "还没解析到视频地址，请稍后再点"))
                        } else {
                            controller.showLines = true
                        }
                    } label: {
                        Image(systemName: "list.bullet.rectangle")
                            .font(.system(size: layout.size(15)))
                            .frame(width: layout.size(28), height: layout.size(28))
                    }
                    .buttonStyle(.plain)
                    .help(L("topbar.lines", "视频线路"))
                }
            }
        }
        .padding(.horizontal, layout.padding(12))
        .frame(height: layout.topBarHeight)
        .background(Color(red: 0.085, green: 0.085, blue: 0.11))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
        }
    }

    private var titleText: String {
        if controller.showMine { return L("nav.mine", "我的") }
        if showSearchHome { return L("app.displayName", "WebFilm") }
        return controller.pageTitle.isEmpty ? currentLabel : controller.pageTitle
    }

    // MARK: - 底栏

    private var bottomBar: some View {
        HStack(spacing: 0) {
            if navEmpty {
                bottomButton(
                    label: L("nav.search", "搜索"),
                    icon: "magnifyingglass",
                    selected: !controller.showMine
                ) {
                    controller.showMine = false
                }
                bottomButton(
                    label: L("nav.mine", "我的"),
                    icon: "person.fill",
                    selected: controller.showMine
                ) {
                    controller.showMine = true
                }
            } else {
                ForEach(bottomItems) { item in
                    bottomButton(
                        label: item.label,
                        icon: iconName(for: item.iconKey),
                        selected: !controller.showMine && controller.selectedPath == item.path
                    ) {
                        controller.selectTab(path: item.path)
                    }
                }
                bottomButton(
                    label: L("nav.mine", "我的"),
                    icon: "person.fill",
                    selected: controller.showMine
                ) {
                    controller.showMine = true
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: layout.bottomBarHeight)
        .background(Color(red: 0.075, green: 0.075, blue: 0.1).opacity(Double(controller.overlayAlpha)))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private func bottomButton(
        label: String,
        icon: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: layout.spacing(3)) {
                Image(systemName: icon)
                    .font(.system(size: layout.iconSize(), weight: selected ? .semibold : .regular))
                Text(label)
                    .font(.system(size: layout.font(.caption)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: layout.bottomBarHeight)
            .foregroundStyle(selected ? Color(argb: prefs.accentColor) : Color.white.opacity(0.65))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func iconName(for key: String) -> String {
        switch key {
        case "home": return "house.fill"
        case "movie": return "film.fill"
        case "tv": return "tv.fill"
        case "variety": return "music.mic"
        case "anime": return "sparkles"
        case "short": return "bolt.fill"
        case "news": return "newspaper.fill"
        case "star": return "star.fill"
        default: return "square.grid.2x2.fill"
        }
    }
}

// MARK: - 搜索首页

struct SearchHomeView: View {
    @ObservedObject var controller: BrowserController
    @ObservedObject var layout = LayoutMetrics.shared
    @ObservedObject var lastFrame = PlayerLastFrameStore.shared

    private func submit() {
        let keyword = controller.searchHomeKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        controller.search(keyword: keyword)
    }

    var body: some View {
        ZStack {
            Color(red: 0.055, green: 0.055, blue: 0.07)
            if let image = lastFrame.frameImage {
                backgroundLayer(image: image)
            }

            VStack(spacing: 0) {
                Spacer()
                searchCard
                Spacer()
            }

            if let snapshot = lastFrame.snapshot, lastFrame.frameImage != nil {
                VStack {
                    Text(resumeHint(snapshot))
                        .layoutFont(.callout)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, layout.padding(16))
                        .padding(.vertical, layout.padding(9))
                        .background(Color.black.opacity(0.72), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
                        .shadow(color: .black.opacity(0.45), radius: layout.size(6), y: layout.size(2))
                        .padding(.horizontal, layout.padding(24))
                        .padding(.top, layout.padding(18))
                        .allowsHitTesting(false)
                    Spacer()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func backgroundLayer(image: NSImage) -> some View {
        GeometryReader { geo in
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture {
            controller.resumeLastPlayback()
        }
    }

    private var searchCard: some View {
        VStack(spacing: layout.spacing(8)) {
            Text(L("app.displayName", "WebFilm"))
                .font(.system(size: layout.font(.largeTitle), weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: layout.size(4), y: layout.size(1))
            Text(L("search.subtitle", "输入片名或演员，搜索影视资源"))
                .font(.system(size: layout.font(.callout)))
                .foregroundStyle(.white.opacity(0.86))
                .shadow(color: .black.opacity(0.6), radius: layout.size(3), y: layout.size(1))
                .padding(.top, layout.spacing(4))
            HStack(spacing: layout.spacing(8)) {
                TextField(L("search.placeholder", "输入片名或演员"), text: $controller.searchHomeKeyword)
                    .textFieldStyle(.plain)
                    .font(.system(size: layout.font(.body)))
                    .foregroundStyle(.white)
                    .padding(.horizontal, layout.padding(12))
                    .frame(height: layout.controlHeight())
                    .background(Color.black.opacity(0.48), in: RoundedRectangle(cornerRadius: layout.radius(8)))
                    .overlay(RoundedRectangle(cornerRadius: layout.radius(8)).stroke(Color.white.opacity(0.22), lineWidth: 1))
                    .onSubmit { submit() }
                Button {
                    submit()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: layout.iconSize(), weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: layout.controlHeight(), height: layout.controlHeight())
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: layout.radius(8)))
                        .contentShape(RoundedRectangle(cornerRadius: layout.radius(8)))
                }
                .buttonStyle(.plain)
                .help(L("search.action", "搜索"))
            }
            .frame(maxWidth: layout.size(460))
            .padding(.top, layout.padding(14))
        }
        .padding(layout.padding(24))
        .background {
            RoundedRectangle(cornerRadius: layout.radius(18))
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: layout.radius(18))
                        .fill(Color.black.opacity(lastFrame.frameImage == nil ? 0.18 : 0.34))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: layout.radius(18))
                        .stroke(Color.white.opacity(0.16), lineWidth: 1)
                )
        }
        .padding(.horizontal, layout.padding(24))
    }

    private func resumeHint(_ snapshot: LastPlaybackSnapshot) -> String {
        let time = formatDuration(snapshot.positionMs)
        if snapshot.episodeName.isEmpty {
            return LF("search.resumeHintSimple", "点击空白处继续播放：%1$@ · %2$@", snapshot.title, time)
        }
        return LF("search.resumeHint", "点击空白处继续播放：%1$@ · %2$@ · %3$@", snapshot.title, snapshot.episodeName, time)
    }
}

// MARK: - 搜索弹窗

struct SearchDialogView: View {
    @ObservedObject var controller: BrowserController
    @ObservedObject var layout = LayoutMetrics.shared

    private func submit() {
        let keyword = controller.searchDialogKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        controller.showSearchDialog = false
        controller.showMine = false
        controller.searchHomeKeyword = keyword
        controller.search(keyword: keyword)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.spacing(14)) {
            Text(L("search.dialog.title", "搜索影片"))
                .layoutFont(.headline)
            TextField(L("search.placeholder", "输入片名或演员"), text: $controller.searchDialogKeyword)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: layout.font(.body)))
                .frame(height: layout.controlHeight())
                .onSubmit { submit() }
            HStack(spacing: layout.spacing(8)) {
                Spacer()
                Button(L("common.cancel", "取消")) {
                    controller.showSearchDialog = false
                }
                .layoutFont(.body)
                .frame(minHeight: layout.controlHeight())
                Button(L("search.action", "搜索")) {
                    submit()
                }
                .layoutFont(.body)
                .frame(minHeight: layout.controlHeight())
                .buttonStyle(.borderedProminent)
                .disabled(controller.searchDialogKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(layout.padding(20))
        .frame(width: layout.size(380))
    }
}

// MARK: - 视频线路

struct LinesSheetView: View {
    @ObservedObject var controller: BrowserController
    @ObservedObject var layout = LayoutMetrics.shared

    private func select(_ line: VideoLine) {
        controller.openWithMedia3(line)
        controller.showLines = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: layout.spacing(4)) {
                Text(L("lines.title", "视频线路"))
                    .font(.system(size: layout.font(.title3), weight: .bold))
                Text(L("lines.subtitle", "选择一集，再选择用哪种方式播放。"))
                    .layoutFont(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, layout.padding(16))
            .padding(.vertical, layout.padding(12))
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(controller.lines, id: \.identity) { line in
                        HStack(spacing: layout.spacing(10)) {
                            Button {
                                select(line)
                            } label: {
                                VStack(alignment: .leading, spacing: layout.spacing(3)) {
                                    Text(line.name + (line.current ? "  ·  \(L("lines.current", "当前"))" : ""))
                                        .layoutFont(.body)
                                        .lineLimit(1)
                                    Text(hostText(line.url))
                                        .layoutFont(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button {
                                controller.downloadLine(line)
                            } label: {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: layout.iconSize()))
                                    .frame(width: layout.controlHeight(), height: layout.controlHeight())
                            }
                            .buttonStyle(.plain)
                            .help(L("lines.download", "下载"))
                        }
                        .padding(.horizontal, layout.padding(16))
                        .padding(.vertical, layout.padding(9))
                        Divider()
                    }
                }
            }
            .frame(minHeight: layout.size(200), maxHeight: layout.size(420))
        }
        .frame(width: layout.size(500))
        .padding(.bottom, layout.padding(8))
    }

    private func hostText(_ url: String) -> String {
        guard let comps = URLComponents(string: url), let host = comps.host else { return url }
        return host
    }
}
