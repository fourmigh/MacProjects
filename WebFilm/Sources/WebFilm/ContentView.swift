import SwiftUI
import AppKit
import PlayerKit
import LayoutKit

struct ContentView: View {
    @ObservedObject var controller = BrowserController.shared
    @ObservedObject var prefs = PlayerPreferences.shared
    @ObservedObject var playerHost = PlayerHost.shared
    @ObservedObject var layout = LayoutMetrics.shared

    private var bottomItems: [NavItem] { controller.bottomNavItems() }
    private var navEmpty: Bool { bottomItems.isEmpty }
    private var showSearchHome: Bool { controller.route == .home && !controller.showMine }
    private var bottomInset: CGFloat {
        layout.bottomBarHeight + layout.spacing(6)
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
        .onExitCommand {
            if playerHost.session != nil {
                playerHost.close()
            } else if controller.canGoBack {
                controller.handleBack()
            }
        }
        .accentColor(Color(argb: prefs.accentColor))
        .sheet(isPresented: Binding(
            get: { controller.showSearchDialog },
            set: { if !$0 { controller.showSearchDialog = false } }
        )) {
            SearchDialogView(controller: controller)
        }
    }

    private var playerRoot: some View {
        ZStack {
            Color(red: 0.055, green: 0.055, blue: 0.07)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                ZStack(alignment: .bottom) {
                    pageContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.bottom, bottomInset)

                    bottomBar

                    if controller.isPageLoading {
                        ZStack {
                            Rectangle()
                                .fill(.ultraThinMaterial)
                                .opacity(Double(controller.loadingGlassOpacity))
                            Color.black.opacity(0.06)
                            VStack(spacing: layout.spacing(10)) {
                                ProgressView()
                                    .controlSize(.large)
                                    .shadow(color: .black.opacity(0.5), radius: 4)
                                Text(L("site.loading", "正在加载…"))
                                    .layoutFont(.callout)
                                    .foregroundStyle(.white.opacity(0.95))
                                    .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                            }
                        }
                        .transition(.opacity)
                        .zIndex(4)
                    }

                    if let toast = controller.toastMessage {
                        Text(toast)
                            .layoutFont(.callout)
                            .foregroundStyle(.white)
                            .padding(.horizontal, layout.padding(14))
                            .padding(.vertical, layout.padding(8))
                            .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: layout.radius(8)))
                            .padding(.horizontal, layout.padding(24))
                            .padding(.bottom, max(0, layout.bottomBarHeight - 4) + layout.spacing(18))
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: controller.isPageLoading)
            }

            if let session = playerHost.session {
                PlayerView(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        if controller.showMine {
            MineView(controller: controller)
        } else {
            switch controller.route {
            case .home:
                SearchHomeView(controller: controller)
            case .category, .search:
                SiteCardsView(controller: controller)
            case .detail:
                SiteDetailView(controller: controller)
            }
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: layout.spacing(10)) {
            if controller.canGoBack && !controller.showMine {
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
            if !controller.showMine {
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

                if controller.route != .home {
                    Button {
                        controller.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: layout.size(15)))
                            .frame(width: layout.size(28), height: layout.size(28))
                    }
                    .buttonStyle(.plain)
                    .help(L("topbar.reload", "刷新"))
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
        if controller.route == .home { return L("app.displayName", "WebFilm") }
        if case .detail = controller.route {
            return controller.detail?.title ?? controller.pageTitle
        }
        return controller.pageTitle.isEmpty ? currentLabel : controller.pageTitle
    }

    // MARK: - 底栏

    private var bottomBar: some View {
        HStack(spacing: 0) {
            if navEmpty {
                bottomButton(
                    label: L("nav.search", "搜索"),
                    icon: "magnifyingglass",
                    selected: !controller.showMine && controller.route == .home
                ) {
                    controller.showSearchHome()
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
                    .font(.system(size: layout.font(.title3)))
                    .foregroundStyle(.white)
                    .padding(.horizontal, layout.padding(16))
                    .frame(height: layout.bottomBarHeight)
                    .background(Color.black.opacity(0.48), in: RoundedRectangle(cornerRadius: layout.radius(10)))
                    .overlay(RoundedRectangle(cornerRadius: layout.radius(10)).stroke(Color.white.opacity(0.22), lineWidth: 1))
                    .onSubmit { submit() }
                Button {
                    submit()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: layout.font(.title3), weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: layout.bottomBarHeight, height: layout.bottomBarHeight)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: layout.radius(10)))
                        .contentShape(RoundedRectangle(cornerRadius: layout.radius(10)))
                }
                .buttonStyle(.plain)
                .help(L("search.action", "搜索"))
            }
            .frame(maxWidth: layout.size(520))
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

    private var canSubmit: Bool {
        !controller.searchDialogKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.spacing(16)) {
            Text(L("search.dialog.title", "搜索影片"))
                .font(.system(size: layout.font(.title2), weight: .bold))

            TextField(L("search.placeholder", "输入片名或演员"), text: $controller.searchDialogKeyword)
                .textFieldStyle(.plain)
                .font(.system(size: layout.font(.title3)))
                .foregroundStyle(.white)
                .padding(.horizontal, layout.padding(14))
                .frame(height: layout.bottomBarHeight)
                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: layout.radius(10)))
                .overlay(
                    RoundedRectangle(cornerRadius: layout.radius(10))
                        .stroke(Color.white.opacity(0.2), lineWidth: 1)
                )
                .onSubmit { submit() }

            HStack(spacing: layout.spacing(12)) {
                Spacer()
                Button {
                    controller.showSearchDialog = false
                } label: {
                    Text(L("common.cancel", "取消"))
                        .font(.system(size: layout.font(.title3), weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: layout.size(150), height: layout.bottomBarHeight)
                        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: layout.radius(10)))
                        .contentShape(RoundedRectangle(cornerRadius: layout.radius(10)))
                }
                .buttonStyle(.plain)

                Button {
                    submit()
                } label: {
                    Text(L("search.action", "搜索"))
                        .font(.system(size: layout.font(.title3), weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: layout.size(150), height: layout.bottomBarHeight)
                        .background(
                            Color.accentColor.opacity(canSubmit ? 1 : 0.4),
                            in: RoundedRectangle(cornerRadius: layout.radius(10))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: layout.radius(10)))
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
            }
        }
        .padding(layout.padding(24))
        .frame(width: layout.size(480))
    }
}
