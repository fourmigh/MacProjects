import SwiftUI
import AppKit
import PlayerKit
import LayoutKit

// MARK: - 带缓存的远程图片加载（补 UA/Referer，避免图片防盗链和占位图）

private final class RemoteImageCache {
    static let shared = RemoteImageCache()
    private let cache = NSCache<NSString, NSImage>()

    func image(for url: String) -> NSImage? {
        cache.object(forKey: url as NSString)
    }

    func store(_ image: NSImage, for url: String) {
        cache.setObject(image, forKey: url as NSString)
    }
}

@MainActor
private final class RemoteImageLoader: ObservableObject {
    @Published var image: NSImage?
    @Published var failed = false
    private var task: URLSessionDataTask?
    private var currentURL: String?
    private var retried = false

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        config.httpMaximumConnectionsPerHost = 8
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }()

    func load(_ urlString: String?, referer: String) {
        let target = urlString ?? ""
        if target == currentURL, image != nil || failed || task != nil { return }
        currentURL = target
        retried = false
        startRequest(target, referer: referer)
    }

    private func startRequest(_ target: String, referer: String) {
        task?.cancel()
        task = nil
        image = nil
        failed = false
        guard let url = URL(string: target), !target.isEmpty else { return }
        if let cached = RemoteImageCache.shared.image(for: target) {
            image = cached
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 18
        request.setValue(Http.mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        if !referer.isEmpty {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        task = Self.session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            guard error == nil,
                  let data,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let loaded = NSImage(data: data) else {
                DispatchQueue.main.async {
                    guard self.currentURL == target else { return }
                    // 图片主机偶发超时，失败后自动重试一次
                    if !self.retried {
                        self.retried = true
                        self.startRequest(target, referer: referer)
                    } else {
                        self.failed = true
                    }
                }
                return
            }
            RemoteImageCache.shared.store(loaded, for: target)
            DispatchQueue.main.async {
                guard self.currentURL == target else { return }
                self.image = loaded
            }
        }
        task?.resume()
    }

}

struct RemoteImageView: View {
    let urlString: String?
    let referer: String

    @StateObject private var loader = RemoteImageLoader()

    init(urlString: String?, referer: String = "https://www.1cbh.cc/") {
        self.urlString = urlString
        self.referer = referer
        self._loader = StateObject(wrappedValue: RemoteImageLoader())
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(
                    colors: [Color.white.opacity(0.10), Color.white.opacity(0.03)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                if let image = loader.image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    Image(systemName: loader.failed ? "photo" : "film")
                        .font(.system(size: 26))
                        .foregroundStyle(.white.opacity(0.28))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .clipped()
        .onAppear { loader.load(urlString, referer: referer) }
        .onChange(of: urlString) { _ in
            loader.load(urlString, referer: referer)
        }
    }
}

/// 原生影片卡片网格：用于栏目页与搜索结果页。
struct SiteCardsView: View {
    @ObservedObject var controller: BrowserController
    @ObservedObject var layout = LayoutMetrics.shared

    private let columns = [
        GridItem(.adaptive(minimum: 144, maximum: 210), spacing: 16, alignment: .top),
    ]

    var body: some View {
        ZStack {
            Color(red: 0.055, green: 0.055, blue: 0.07)
            if controller.cardsLoading {
                VStack(spacing: layout.spacing(10)) {
                    ProgressView()
                    Text(L("site.loading", "正在加载…"))
                        .layoutFont(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = controller.cardsError {
                errorView(error)
            } else if controller.cards.isEmpty {
                VStack(spacing: layout.spacing(8)) {
                    Image(systemName: "film")
                        .font(.system(size: layout.size(34)))
                        .foregroundStyle(.secondary)
                    Text(L("site.empty", "没有找到内容，请稍后重试"))
                        .layoutFont(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: layout.spacing(18)) {
                        ForEach(Array(controller.cards.enumerated()), id: \.element.id) { index, card in
                            Button {
                                controller.openDetail(card)
                            } label: {
                                SiteCardView(card: card)
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity, alignment: .top)
                            .onAppear {
                                // 距离末尾还有 6 个时提前加载下一页
                                if index >= controller.cards.count - 6 {
                                    controller.prefetchNextPage()
                                }
                            }
                        }
                    }
                    .padding(.horizontal, layout.padding(16))
                    .padding(.top, layout.padding(14))
                    .padding(.bottom, layout.padding(18))

                    if controller.cardsLoadingMore {
                        HStack(spacing: layout.spacing(6)) {
                            ProgressView().controlSize(.small)
                            Text(L("site.loadingMore", "正在加载更多…"))
                                .layoutFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.bottom, layout.padding(16))
                    }
                }
            }
        }
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: layout.spacing(10)) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: layout.size(34)))
                .foregroundStyle(.secondary)
            Text(message)
                .layoutFont(.callout)
                .foregroundStyle(.secondary)
            Button(L("common.retry", "重试")) {
                controller.reload()
            }
            .layoutFont(.body)
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SiteCardView: View {
    let card: SiteVideoCard
    @ObservedObject var layout = LayoutMetrics.shared

    var body: some View {
        VStack(alignment: .leading, spacing: layout.spacing(6)) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: layout.radius(8))
                    .fill(Color.white.opacity(0.06))
                RemoteImageView(urlString: card.posterUrl, referer: referer)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !card.quality.isEmpty {
                    Text(card.quality)
                        .font(.system(size: layout.font(.caption2), weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, layout.padding(6))
                        .padding(.vertical, layout.padding(2))
                        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: layout.radius(4)))
                        .padding(layout.padding(6))
                }
            }
            .aspectRatio(2 / 3, contentMode: .fit)
            .clipped()

            Text(card.title)
                .font(.system(size: layout.font(.callout), weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
    }

    private var referer: String {
        guard let comps = URLComponents(string: card.pageUrl), let host = comps.host else {
            return "https://www.1cbh.cc/"
        }
        return "\(comps.scheme ?? "https")://\(host)/"
    }
}

/// 原生详情页：大图主视觉、元数据、完整剧情简介与选集/线路。
struct SiteDetailView: View {
    @ObservedObject var controller: BrowserController
    @ObservedObject var layout = LayoutMetrics.shared

    private let lineColumns = [
        GridItem(.adaptive(minimum: 126, maximum: 210), spacing: 10),
    ]

    private var cardBackground: Color {
        Color(red: 0.075, green: 0.075, blue: 0.10)
    }

    var body: some View {
        ZStack {
            Color(red: 0.055, green: 0.055, blue: 0.07)
            if controller.detailLoading {
                VStack(spacing: layout.spacing(10)) {
                    ProgressView()
                    Text(L("site.loading", "正在加载…"))
                        .layoutFont(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = controller.detailError {
                VStack(spacing: layout.spacing(10)) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: layout.size(34)))
                        .foregroundStyle(.secondary)
                    Text(error)
                        .layoutFont(.callout)
                        .foregroundStyle(.secondary)
                    Button(L("common.retry", "重试")) {
                        controller.reload()
                    }
                    .layoutFont(.body)
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let detail = controller.detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: layout.spacing(16)) {
                        hero(detail)
                        summaryCard(detail)
                        episodesCard(detail)
                    }
                    .frame(maxWidth: layout.size(1040), alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, layout.padding(18))
                    .padding(.top, layout.padding(16))
                    .padding(.bottom, layout.padding(22))
                }
            }
        }
    }

    private func referer(_ detail: SiteDetail) -> String {
        guard let comps = URLComponents(string: detail.pageUrl), let host = comps.host else {
            return "https://www.1cbh.cc/"
        }
        return "\(comps.scheme ?? "https")://\(host)/"
    }

    private func hero(_ detail: SiteDetail) -> some View {
        let ref = referer(detail)
        return ZStack(alignment: .bottomLeading) {
            RemoteImageView(urlString: detail.posterUrl, referer: ref)
                .frame(maxWidth: .infinity)
                .frame(height: layout.size(250))
                .clipped()
                .blur(radius: 30)
                .opacity(0.32)
                .allowsHitTesting(false)

            LinearGradient(
                colors: [Color.clear, cardBackground.opacity(0.78), cardBackground],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            HStack(alignment: .bottom, spacing: layout.spacing(20)) {
                RemoteImageView(urlString: detail.posterUrl, referer: ref)
                    .frame(width: layout.size(216), height: layout.size(310))
                    .clipShape(RoundedRectangle(cornerRadius: layout.radius(12)))
                    .overlay(
                        RoundedRectangle(cornerRadius: layout.radius(12))
                            .stroke(Color.white.opacity(0.14), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.45), radius: layout.size(14), y: layout.size(6))

                VStack(alignment: .leading, spacing: layout.spacing(9)) {
                    Text(detail.title)
                        .font(.system(size: layout.font(.title), weight: .bold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)

                    chips(detail)

                    if !detail.updated.isEmpty || !detail.popularity.isEmpty {
                        HStack(spacing: layout.spacing(14)) {
                            if !detail.updated.isEmpty {
                                Text("\(L("detail.updated", "更新")) \(detail.updated)")
                            }
                            if !detail.popularity.isEmpty {
                                Text("\(L("detail.popularity", "人气")) \(detail.popularity)")
                            }
                        }
                        .font(.system(size: layout.font(.caption)))
                        .foregroundStyle(.white.opacity(0.55))
                    }

                    if !detail.actors.isEmpty {
                        infoRow(L("detail.actors", "主演"), detail.actors, lineLimit: 3)
                    }
                    if !detail.director.isEmpty {
                        infoRow(L("detail.director", "导演"), detail.director, lineLimit: 2)
                    }

                    Spacer(minLength: 0)

                    if let first = controller.detailResumeLine(detail.lines) {
                        let resume = controller.detailHasProgress(first)
                        Button {
                            controller.playLine(first)
                        } label: {
                            HStack(spacing: layout.spacing(8)) {
                                Image(systemName: "play.fill")
                                Text(LF(resume ? "detail.resumeEpisode" : "detail.playEpisode",
                                        resume ? "继续播放 %1$@" : "立即播放 %1$@", first.name))
                                    .lineLimit(1)
                            }
                            .font(.system(size: layout.font(.headline), weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, layout.padding(24))
                            .frame(minWidth: layout.size(220), minHeight: layout.bottomBarHeight)
                            .background(
                                Color.accentColor,
                                in: RoundedRectangle(cornerRadius: layout.radius(10))
                            )
                            .contentShape(RoundedRectangle(cornerRadius: layout.radius(10)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, layout.padding(4))
            }
            .padding(layout.padding(18))
        }
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: layout.radius(16))
                .fill(cardBackground)
        )
        .clipShape(RoundedRectangle(cornerRadius: layout.radius(16)))
        .overlay(
            RoundedRectangle(cornerRadius: layout.radius(16))
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func chips(_ detail: SiteDetail) -> some View {
        let items: [(String, String)] = [
            (L("detail.score", "评分"), detail.score),
            (L("detail.type", "类型"), detail.type),
            (L("detail.region", "地区"), detail.region),
            (L("detail.year", "年份"), detail.year),
        ].filter { !$0.1.isEmpty }
        if !items.isEmpty {
            HStack(spacing: layout.spacing(8)) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 4) {
                        Text(item.0)
                            .foregroundStyle(.white.opacity(0.55))
                        Text(item.1)
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    .font(.system(size: layout.font(.caption), weight: .medium))
                    .padding(.horizontal, layout.padding(9))
                    .padding(.vertical, layout.padding(4))
                    .background(Color.white.opacity(0.09), in: Capsule())
                }
            }
        }
    }

    private func infoRow(_ label: String, _ value: String, lineLimit: Int) -> some View {
        HStack(alignment: .top, spacing: layout.spacing(8)) {
            Text(label)
                .font(.system(size: layout.font(.caption)))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: layout.size(34), alignment: .leading)
            Text(value)
                .font(.system(size: layout.font(.callout)))
                .foregroundStyle(.white.opacity(0.82))
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func summaryCard(_ detail: SiteDetail) -> some View {
        VStack(alignment: .leading, spacing: layout.spacing(10)) {
            Text(L("detail.summary", "剧情简介"))
                .font(.system(size: layout.font(.headline), weight: .semibold))
                .foregroundStyle(.white)
            if detail.summary.isEmpty {
                Text(L("detail.noSummary", "暂无剧情简介"))
                    .layoutFont(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text(detail.summary)
                    .font(.system(size: layout.font(.body)))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(layout.padding(18))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: layout.radius(14))
                .fill(cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: layout.radius(14))
                .stroke(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    private func episodesCard(_ detail: SiteDetail) -> some View {
        VStack(alignment: .leading, spacing: layout.spacing(12)) {
            HStack(alignment: .firstTextBaseline) {
                Text(L("detail.episodes", "选集 / 线路"))
                    .font(.system(size: layout.font(.headline), weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                if !detail.lines.isEmpty {
                    Text(LF("detail.episodeCount", "%1$d 集", detail.lines.count))
                        .layoutFont(.caption)
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            if detail.lines.isEmpty {
                Text(L("detail.noLines", "暂未解析到可播放线路，请稍后重试"))
                    .layoutFont(.callout)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: lineColumns, spacing: layout.spacing(10)) {
                    ForEach(Array(detail.lines.enumerated()), id: \.element.identity) { _, line in
                        let progress = controller.detailProgress(for: line)
                        let hasProgress = progress.map { $0.positionMs > 0 || $0.durationMs > 0 } ?? false
                        let isLast = controller.detailIsLastWatched(line)
                        let completed = hasProgress && (progress?.durationMs ?? 0) > 0
                            && (progress?.positionMs ?? 0) >= (progress?.durationMs ?? 0) - 30_000
                        let fraction: CGFloat = {
                            guard let progress, progress.durationMs > 0 else { return 0 }
                            return min(max(CGFloat(progress.positionMs) / CGFloat(progress.durationMs), 0), 1)
                        }()
                        let accent = Color(argb: PlayerPreferences.shared.accentColor)

                        HStack(alignment: .center, spacing: layout.spacing(4)) {
                            Button {
                                controller.playLine(line)
                            } label: {
                                VStack(alignment: .leading, spacing: layout.spacing(4)) {
                                    HStack(spacing: layout.spacing(6)) {
                                        Image(systemName: completed ? "checkmark.circle.fill" : (isLast ? "play.circle.fill" : "play.circle"))
                                        Text(line.name)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .layoutFont(.callout)
                                    .foregroundStyle(.white)

                                    if let progress, hasProgress {
                                        GeometryReader { geo in
                                            ZStack(alignment: .leading) {
                                                Capsule().fill(Color.white.opacity(isLast ? 0.28 : 0.12))
                                                Capsule()
                                                    .fill(completed ? (isLast ? Color.white : Color.green.opacity(0.8)) : (isLast ? Color.white : accent))
                                                    .frame(width: geo.size.width * fraction)
                                            }
                                        }
                                        .frame(height: max(3, layout.size(4)))

                                        Text(progressText(progress))
                                            .font(.system(size: layout.font(.caption2)))
                                            .foregroundStyle(.white.opacity(isLast ? 0.9 : 0.62))
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, layout.padding(10))
                                .padding(.vertical, layout.padding(7))
                                .frame(minHeight: layout.bottomBarHeight, alignment: .leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    isLast ? accent : Color.clear,
                                    in: RoundedRectangle(cornerRadius: layout.radius(8))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: layout.radius(8))
                                        .stroke(Color.white.opacity(isLast ? 0.0 : 0.09), lineWidth: 1)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button {
                                controller.downloadLine(line)
                            } label: {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: layout.iconSize()))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .frame(width: layout.controlHeight(), height: layout.controlHeight())
                                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: layout.radius(8)))
                            }
                            .buttonStyle(.plain)
                            .help(L("lines.download", "下载"))
                        }
                    }
                }
            }
        }
        .padding(layout.padding(18))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: layout.radius(14))
                .fill(cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: layout.radius(14))
                .stroke(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    private func progressText(_ progress: EpisodeProgress) -> String {
        let position = formatDuration(progress.positionMs)
        if progress.durationMs > 0 {
            if progress.positionMs >= progress.durationMs - 30_000 {
                return LF("detail.watched", "已看完 · %1$@", position)
            }
            return LF("detail.progressDetail", "看到 %1$@ / %2$@", position, formatDuration(progress.durationMs))
        }
        return LF("detail.progressPosition", "看到 %1$@", position)
    }
}
