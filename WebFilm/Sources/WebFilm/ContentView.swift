import SwiftUI
import WebKit
import PlayerKit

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

    private var bottomItems: [NavItem] { controller.bottomNavItems() }
    private var navEmpty: Bool { controller.navReady && bottomItems.isEmpty }
    private var showSearchHome: Bool { navEmpty && !controller.searchResult }

    private var currentLabel: String {
        if let item = bottomItems.first(where: { $0.path == controller.selectedPath }) {
            return item.label
        }
        return bottomItems.first?.label ?? L("nav.home", "首页")
    }

    var body: some View {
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
                    .frame(height: 2)
                }

                ZStack(alignment: .bottom) {
                    WebViewContainer(webView: controller.webView)
                        .opacity(controller.showMine || showSearchHome ? 0 : 1)
                        .allowsHitTesting(!(controller.showMine || showSearchHome))

                    if showSearchHome {
                        SearchHomeView(controller: controller)
                            .padding(.bottom, controller.navReady ? 64 : 0)
                    }

                    if controller.showMine {
                        MineView(controller: controller)
                            .padding(.bottom, controller.navReady ? 64 : 0)
                    }

                    if controller.navReady {
                        bottomBar
                    }

                    if let toast = controller.toastMessage {
                        Text(toast)
                            .font(.callout)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 8))
                            .padding(.horizontal, 24)
                            .padding(.bottom, (controller.navReady ? 54 : 0) + 18)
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
        .preferredColorScheme(.dark)
        .onExitCommand {
            if playerHost.session != nil {
                playerHost.close()
            }
        }
        .accentColor(Color(argb: prefs.accentColor))
        .onAppear {
            controller.refreshUserScripts()
            controller.setContentBottomInset(controller.navReady ? 64 : 0)
        }
        .onChange(of: controller.navReady) { ready in
            controller.setContentBottomInset(ready ? 64 : 0)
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

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 10) {
            if !controller.showMine && !showSearchHome {
                Button {
                    controller.handleBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help(L("topbar.back", "返回"))
            }
            Text(titleText)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 12)
            if !controller.showMine && !showSearchHome {
                Button {
                    controller.searchDialogKeyword = ""
                    controller.showSearchDialog = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help(L("topbar.search", "搜索"))

                Button {
                    controller.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 28, height: 28)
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
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .help(L("topbar.lines", "视频线路"))
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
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
        .frame(height: 58)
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
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: selected ? .semibold : .regular))
                Text(label)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 58)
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

    private func submit() {
        let keyword = controller.searchHomeKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        controller.search(keyword: keyword)
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            Text(L("app.displayName", "WebFilm"))
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(.white)
            Text(L("search.subtitle", "输入片名或演员，搜索影视资源"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
            HStack(spacing: 8) {
                TextField(L("search.placeholder", "输入片名或演员"), text: $controller.searchHomeKeyword)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.12), lineWidth: 1))
                    .onSubmit { submit() }
                Button {
                    submit()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.borderedProminent)
                .help(L("search.action", "搜索"))
            }
            .frame(maxWidth: 460)
            .padding(.top, 22)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.055, green: 0.055, blue: 0.07))
    }
}

// MARK: - 搜索弹窗

struct SearchDialogView: View {
    @ObservedObject var controller: BrowserController

    private func submit() {
        let keyword = controller.searchDialogKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        controller.showSearchDialog = false
        controller.showMine = false
        controller.searchHomeKeyword = keyword
        controller.search(keyword: keyword)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("search.dialog.title", "搜索影片"))
                .font(.headline)
            TextField(L("search.placeholder", "输入片名或演员"), text: $controller.searchDialogKeyword)
                .textFieldStyle(.roundedBorder)
                .onSubmit { submit() }
            HStack {
                Spacer()
                Button(L("common.cancel", "取消")) {
                    controller.showSearchDialog = false
                }
                Button(L("search.action", "搜索")) {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .disabled(controller.searchDialogKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

// MARK: - 视频线路

struct LinesSheetView: View {
    @ObservedObject var controller: BrowserController
    @ObservedObject var prefs = PlayerPreferences.shared

    private func select(_ line: VideoLine) {
        switch prefs.defaultPlayer {
        case .media3:
            controller.openWithMedia3(line)
        case .external:
            controller.setCurrentPlayer("external")
            controller.openExternally(line)
        case .web:
            controller.setCurrentPlayer("web")
        }
        controller.showLines = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("lines.title", "视频线路"))
                    .font(.title3.bold())
                Text(L("lines.subtitle", "选择一集，再选择用哪种方式播放。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(controller.lines, id: \.identity) { line in
                        HStack(spacing: 10) {
                            Button {
                                select(line)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(line.name + (line.current ? "  ·  \(L("lines.current", "当前"))" : ""))
                                        .font(.body)
                                        .lineLimit(1)
                                    Text(hostText(line.url))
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
                                controller.downloadLine(line)
                            } label: {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 16))
                            }
                            .buttonStyle(.plain)
                            .help(L("lines.download", "下载"))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        Divider()
                    }
                }
            }
            .frame(minHeight: 200, maxHeight: 420)
        }
        .frame(width: 500)
        .padding(.bottom, 8)
    }

    private func hostText(_ url: String) -> String {
        guard let comps = URLComponents(string: url), let host = comps.host else { return url }
        return host
    }
}
