import Foundation

/// 原生站点数据层：只通过 HTTP 获取 HTML 并解析需要的字段。
enum SiteClient {
    private static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " +
        "(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    // MARK: - 请求

    static func fetchHTML(_ urlString: String) async -> String? {
        guard let url = URL(string: urlString) else { return nil }
        let headers = [
            "User-Agent": Http.mobileUA,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8",
        ]
        if let text = await requestHTML(url: url, headers: headers) {
            return text
        }
        return await requestHTML(url: url, headers: [
            "User-Agent": desktopUA,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        ])
    }

    private static func requestHTML(url: URL, headers: [String: String]) async -> String? {
        guard let (data, http) = await Http.data(url: url, headers: headers, timeout: 12),
              (200...299).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8),
              !html.isEmpty else {
            return nil
        }
        return html
    }

    static func fetchHTML(baseUrl: String, path: String) async -> String? {
        let root = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.lowercased().hasPrefix("http://") || path.lowercased().hasPrefix("https://") {
            return await fetchHTML(path)
        }
        let joined = path.hasPrefix("/") ? root + path : root + "/" + path
        return await fetchHTML(joined)
    }

    // MARK: - 栏目

    static func navItems(baseUrl: String) async -> [NavItem] {
        guard let html = await fetchHTML(baseUrl: baseUrl, path: "/index.html") else { return [] }
        let candidates = parseNav(html: html, baseUrl: baseUrl)
        return await validateNavItems(candidates, baseUrl: baseUrl)
    }

    /// 并发检测栏目页是否真的能解析出影片；打不开/无影片的栏目直接隐藏。
    private static func validateNavItems(_ items: [NavItem], baseUrl: String) async -> [NavItem] {
        guard !items.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, Bool).self) { group in
            for (index, item) in items.enumerated() {
                group.addTask {
                    if item.path == "/index.html" { return (index, true) }
                    let page = await categoryPage(baseUrl: baseUrl, path: item.path)
                    return (index, !page.cards.isEmpty)
                }
            }
            var valid = Set<Int>()
            for await result in group where result.1 {
                valid.insert(result.0)
            }
            return items.enumerated().filter { valid.contains($0.offset) }.map { $0.element }
        }
    }

    static func parseNav(html: String, baseUrl: String) -> [NavItem] {
        let rootHost = URL(string: baseUrl)?.host?.lowercased() ?? ""
        let menuBlocks = html.allMatches("<ul[^>]*class=[\"'][^\"']*myci-header__menu[^\"']*[\"'][^>]*>([\\s\\S]*?)</ul>")
        let menuHTML = menuBlocks.map { $0.count > 1 ? $0[1] : "" }.joined(separator: "\n")
        let sourceHTML = menuHTML.isEmpty ? html : menuHTML
        let matches = sourceHTML.allMatches("<a[^>]*href=[\"']([^\"']+)[\"'][^>]*>([\\s\\S]*?)</a>")
        var result: [(label: String, path: String)] = []
        var seen = Set<String>()

        for match in matches {
            let href = match[1].htmlUnescaped.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = match[2].strippingHTML.htmlUnescaped
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !href.isEmpty, !label.isEmpty, label.count <= 12 else { continue }
            let lower = href.lowercased()
            if lower.hasPrefix("javascript") || lower.hasPrefix("#") || lower.hasPrefix("mailto") {
                continue
            }
            if lower.contains("/v/") || lower.contains("/p/") || lower.contains("/search/") ||
                lower.contains("/public/") || lower.contains("javascript") {
                continue
            }
            if lower.hasSuffix(".css") || lower.hasSuffix(".js") || lower.contains("login") ||
                lower.contains("register") || lower.contains("app") || lower.contains("download") {
                continue
            }
            if ["公告", "留言", "登录", "注册", "下载", "APP", "客户端", "广告", "更多"].contains(where: { label.contains($0) }) {
                continue
            }
            var path = href
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                guard let url = URL(string: href), let host = url.host?.lowercased() else { continue }
                if !rootHost.isEmpty && host != rootHost && !host.hasSuffix(".\(rootHost)") { continue }
                path = url.path + (url.query.map { "?" + $0 } ?? "")
            }
            guard path.hasPrefix("/"), !seen.contains(path) else { continue }
            seen.insert(path)
            result.append((label, path))
        }

        return result.prefix(12).map { item in
            NavItem(label: item.label, path: item.path, iconKey: iconKeyFor(item.label))
        }
    }

    private static func iconKeyFor(_ label: String) -> String {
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

    // MARK: - 分类/搜索结果

    static func search(baseUrl: String, keyword: String) async -> [SiteVideoCard] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var comps = URLComponents(string: baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/public/auto/search1.html")
        comps?.queryItems = [URLQueryItem(name: "keyword", value: trimmed)]
        guard let url = comps?.url?.absoluteString,
              let html = await fetchHTML(url) else { return [] }
        return parseCards(html: html, baseUrl: baseUrl)
    }

    static func category(baseUrl: String, path: String) async -> [SiteVideoCard] {
        let page = await categoryPage(baseUrl: baseUrl, path: path)
        return page.cards
    }

    static func categoryPage(baseUrl: String, path: String) async -> (cards: [SiteVideoCard], nextPath: String?) {
        guard let html = await fetchHTML(baseUrl: baseUrl, path: path) else { return ([], nil) }
        return (parseCards(html: html, baseUrl: baseUrl), parseNextPath(html: html, baseUrl: baseUrl, currentPath: path))
    }

    private static func parseNextPath(html: String, baseUrl: String, currentPath: String) -> String? {
        let matches = html.allMatches("<a[^>]*href=[\"']([^\"']+)[\"'][^>]*>([\\s\\S]*?)</a>")
        for match in matches {
            let href = match[1].htmlUnescaped.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = match[2].strippingHTML
            let lower = href.lowercased()
            guard !href.isEmpty, lower.hasPrefix("http") || lower.hasPrefix("/") else { continue }
            let isNext = text.contains("下一页") || text.contains("下页") ||
                lower.contains("next") || lower.contains("page=") ||
                lower.contains("page/") || lower.contains("-2.html") || lower.contains("_2.html")
            guard isNext else { continue }
            if lower.hasPrefix("http") {
                guard let url = URL(string: href),
                      let rootHost = URL(string: baseUrl)?.host?.lowercased(),
                      let host = url.host?.lowercased(),
                      host == rootHost || host.hasSuffix(".\(rootHost)") else { continue }
                var path = url.path
                if let query = url.query { path += "?" + query }
                if path != currentPath { return path }
            } else if href != currentPath {
                return href
            }
        }
        return nil
    }

    static func parseCards(html: String, baseUrl: String) -> [SiteVideoCard] {
        struct Draft {
            let videoId: String
            let sid: String
            var title: String
            var poster: String?
            var quality: String
        }
        var records: [String: Draft] = [:]
        var order: [String] = []

        func merge(videoId: String, sid: String, title rawTitle: String, poster: String?, quality: String) {
            let key = "\(videoId)/\(sid)"
            let title = cleanCardTitle(rawTitle)
            let cleanQuality = quality.trimmingCharacters(in: .whitespacesAndNewlines)
            if var existing = records[key] {
                if existing.title.isEmpty && !title.isEmpty { existing.title = title }
                if existing.poster == nil, let poster { existing.poster = poster }
                if existing.quality.isEmpty && !cleanQuality.isEmpty { existing.quality = cleanQuality }
                records[key] = existing
            } else {
                records[key] = Draft(
                    videoId: videoId,
                    sid: sid,
                    title: title,
                    poster: poster,
                    quality: cleanQuality
                )
                order.append(key)
            }
        }

        // 1) 搜索结果常见的 <li> 卡片（包含 h3.title、pic-text 等结构）
        for match in html.allMatches("<li[^>]*>([\\s\\S]*?)</li>") {
            let block = match.count > 1 ? match[1] : ""
            guard let href = block.firstMatch("href=[\"'][^\"']*/v/(\\d+)/(\\d+)") else { continue }
            let videoId = href[1]
            let sid = href[2]
            let title = block.firstMatch("<h[1-6][^>]*>[\\s\\S]*?<a[^>]*>([\\s\\S]*?)</a>")?[1]
                ?? block.firstMatch("title=[\"']([^\"']+)[\"']")?[1]
                ?? block.firstMatch("alt=[\"']([^\"']+)[\"']")?[1]
                ?? ""
            let quality = block.firstMatch("class=[\"'][^\"']*pic-text[^\"']*[\"'][^>]*>\\s*([^<]+)")?[1] ?? ""
            let poster = extractPoster(from: block, baseUrl: baseUrl)
            merge(videoId: videoId, sid: sid, title: title, poster: poster, quality: quality)
        }

        // 2) 通用卡片：以 /v/{id}/{sid} 链接为中心，从链接本身与附近内容提取字段，同一影片合并字段。
        let pattern = "<a[^>]*href=[\"']([^\"']*/v/(\\d+)/(\\d+)[^\"']*)[\"'][^>]*>([\\s\\S]*?)</a>"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        for match in matches {
            let videoId = ns.substring(with: match.range(at: 2))
            let sid = ns.substring(with: match.range(at: 3))
            let full = ns.substring(with: match.range)
            let opening = full.firstMatch("<a[^>]*>")?[0] ?? full
            let inner = ns.substring(with: match.range(at: 4))
            let fullRange = match.range
            let regionStart = fullRange.location
            let regionEnd = min(ns.length, NSMaxRange(fullRange) + 1200)
            let around = ns.substring(with: NSRange(location: regionStart, length: regionEnd - regionStart))

            var title = opening.firstMatch("title=[\"']([^\"']+)[\"']")?[1] ?? ""
            if title.isEmpty {
                let innerText = inner.strippingHTML.htmlUnescaped.trimmingCharacters(in: .whitespacesAndNewlines)
                if !isGenericCardText(innerText) { title = innerText }
            }
            if title.isEmpty {
                title = inner.firstMatch("alt=[\"']([^\"']+)[\"']")?[1] ?? ""
            }
            if title.isEmpty {
                // 同一 href 的标题链接通常紧跟在海报链接后面
                let sameLink = around.firstMatch(
                    "<a[^>]*href=[\"'][^\"']*/v/\(videoId)/\(sid)[^\"']*[\"'][^>]*>([\\s\\S]*?)</a>"
                )?[1] ?? ""
                let sameText = sameLink.strippingHTML.htmlUnescaped.trimmingCharacters(in: .whitespacesAndNewlines)
                if !isGenericCardText(sameText) { title = sameText }
            }
            if title.isEmpty {
                title = around.firstMatch("<h3[^>]*>[\\s\\S]*?<a[^>]*>([\\s\\S]*?)</a>")?[1]
                    ?? around.firstMatch("class=[\"'][^\"']*(?:title|name)[^\"']*[\"'][^>]*>\\s*([^<]+)")?[1]
                    ?? ""
            }
            let quality = around.firstMatch("class=[\"'][^\"']*pic-text[^\"']*[\"'][^>]*>\\s*([^<]+)")?[1]
                ?? around.firstMatch("<span[^>]*>\\s*((?:HD|4K|1080[Pp]|720[Pp]|蓝光|超清|高清|中字|完结)[^<]*)</span>")?[1]
                ?? ""
            let poster = extractPoster(from: inner, baseUrl: baseUrl)
                ?? extractPoster(from: around, baseUrl: baseUrl)
            merge(videoId: videoId, sid: sid, title: title, poster: poster, quality: quality)
        }

        return order.compactMap { key in
            // 没有海报的条目通常来自热播榜/文字列表，不作为影片卡片展示，避免空白占位。
            guard let draft = records[key], !draft.title.isEmpty, draft.poster != nil else { return nil }
            return SiteVideoCard(
                videoId: draft.videoId,
                sid: draft.sid,
                title: draft.title,
                posterUrl: draft.poster,
                quality: draft.quality,
                baseUrl: baseUrl
            )
        }
    }

    private static func isGenericCardText(_ text: String) -> Bool {
        if text.isEmpty || text.count > 40 { return true }
        let generic: Set<String> = ["查看详情", "播放", "立即播放", "详情", "HD", "4K", "高清", "超清", "蓝光", "中字", "更新"]
        if generic.contains(text) { return true }
        if text.range(of: "^(HD|4K|1080[Pp]|720[Pp]|蓝光|超清|高清|中字|国语|完结|已完结|查看详情|全\\d+集.*|更新至.*)$", options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static func cleanCardTitle(_ raw: String) -> String {
        var text = raw.strippingHTML.htmlUnescaped
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "" }
        if text.hasPrefix("《") && text.hasSuffix("》") && text.count > 2 {
            text = String(text.dropFirst().dropLast())
        }
        return String(text.prefix(80))
    }

    private static func extractPoster(from html: String, baseUrl: String) -> String? {
        // 海报既可能在 <img src/data-original>，也可能是 <div class="...lazyload" data-original="...">。
        let tags = html.allMatches("<[a-zA-Z][^>]*>")
        for tagMatch in tags {
            let tag = tagMatch.first ?? ""
            let raw = tag.firstMatch("data-original=[\"']([^\"']+)[\"']")?[1]
                ?? tag.firstMatch("data-src=[\"']([^\"']+)[\"']")?[1]
                ?? tag.firstMatch("data-lazy=[\"']([^\"']+)[\"']")?[1]
                ?? tag.firstMatch("src=[\"']([^\"']+)[\"']")?[1]
            guard var value = raw?.htmlUnescaped.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { continue }
            let lower = value.lowercased()
            if lower.hasPrefix("data:") || lower.hasSuffix(".gif") ||
                lower.contains("load.gif") || lower.contains("loading") || lower.contains("placeholder") ||
                lower.contains("spacer") || lower.contains("/static/") || lower.contains("/data/uploadfile/") ||
                lower.contains("logo") || lower.contains("icon_") || lower.hasSuffix(".ico") ||
                lower.contains("ads") || lower.contains("avatar") {
                continue
            }
            if value.hasPrefix("//") { value = "https:" + value }
            if value.hasPrefix("/") { value = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + value }
            if value.hasPrefix("http://") || value.hasPrefix("https://") { return value }
        }
        return nil
    }

    // MARK: - 详情/线路

    static func detail(card: SiteVideoCard, baseUrl: String) async -> SiteDetail? {
        let root = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let detailURL = "\(root)/v/\(card.videoId)/\(card.sid)"
        async let detailRequest = fetchHTML(detailURL)
        async let playRequest = fetchHTML(card.pageUrl)
        let (detailHTML, playHTML) = await (detailRequest, playRequest)
        guard let html = detailHTML ?? playHTML else { return nil }
        return parseDetail(html: html, playHTML: playHTML ?? html, card: card, baseUrl: baseUrl)
    }

    static func parseDetail(html: String, playHTML: String, card: SiteVideoCard, baseUrl: String) -> SiteDetail {
        let title = parseDetailTitle(html: html, fallback: card.title)
        let poster = parseDetailPoster(html: html, baseUrl: baseUrl) ?? card.posterUrl
        let summary = parseSummary(html: html)
        let score = html.firstMatch("<span[^>]*class=[\"'][^\"']*score[^\"']*[\"'][^>]*>\\s*([^<]+)")?[1]
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let meta = parseMetadata(html: html)
        var lines = parseLines(html: playHTML)
        if lines.isEmpty, playHTML != html {
            lines = parseLines(html: html)
        }
        if lines.isEmpty, let url = PlayPageResolver.parse(html: playHTML) {
            lines = [VideoLine(name: "默认线路", url: url, id: "0", current: true)]
        }
        return SiteDetail(
            pageUrl: card.pageUrl,
            videoId: card.videoId,
            sid: card.sid,
            title: title,
            posterUrl: poster,
            summary: summary,
            score: score,
            type: meta.type,
            region: meta.region,
            year: meta.year,
            actors: meta.actors,
            director: meta.director,
            updated: meta.updated,
            popularity: meta.popularity,
            lines: lines
        )
    }

    private static func parseDetailTitle(html: String, fallback: String) -> String {
        if let h1 = html.firstMatch("<h1[^>]*>([\\s\\S]*?)</h1>")?[1] {
            let withoutScore = h1.replacingOccurrences(
                of: "<span[^>]*class=[\"'][^\"']*score[^\"']*[\"'][^>]*>[\\s\\S]*?</span>",
                with: "",
                options: .regularExpression
            )
            let title = cleanDetailTitle(withoutScore, fallback: fallback)
            if !title.isEmpty { return title }
        }
        let raw = metaContent(html, key: "og:title")
            ?? firstTagContent(html, tag: "title")
            ?? fallback
        return cleanDetailTitle(raw, fallback: fallback)
    }

    private static func parseDetailPoster(html: String, baseUrl: String) -> String? {
        if let thumbRange = html.range(of: "myci-content__thumb") {
            let after = String(html[thumbRange.lowerBound...].prefix(1600))
            if let poster = extractPoster(from: after, baseUrl: baseUrl) { return poster }
        }
        if let og = metaContent(html, key: "og:image") {
            return og
        }
        return nil
    }

    private static func parseSummary(html: String) -> String {
        var raw = ""
        let patterns = [
            "<span[^>]*class=[\"'][^\"']*desc_info[^\"']*[\"'][^>]*>([\\s\\S]*?)</span>",
            "剧情简介[\\s\\S]{0,600}?<p[^>]*>([\\s\\S]*?)</p>",
            "<p[^>]*class=[\"'][^\"']*desc[^\"']*[\"'][^>]*>([\\s\\S]*?)</p>",
        ]
        for pattern in patterns {
            if let match = html.firstMatch(pattern), match.count > 1 {
                let text = cleanSummary(match[1])
                if !text.isEmpty { raw = text; break }
            }
        }
        if raw.isEmpty {
            raw = cleanSummary(metaContent(html, key: "description") ?? metaContent(html, key: "og:description") ?? "")
        }
        if raw.count > 1200 { raw = String(raw.prefix(1200)) + "…" }
        return raw
    }

    private static func cleanSummary(_ raw: String) -> String {
        var text = raw.strippingHTML.htmlUnescaped
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["简介：", "简介:", "剧情简介：", "剧情简介:"] {
            if text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        // meta description 模板前缀：茶杯狐为您提供...
        if let range = text.range(of: "简介：") ?? text.range(of: "简介:") {
            let candidate = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.count > 12 { text = candidate }
        }
        return text
    }

    private static func parseMetadata(html: String) -> (type: String, region: String, year: String, actors: String, director: String, updated: String, popularity: String) {
        func value(after label: String, in text: String) -> String {
            let escaped = NSRegularExpression.escapedPattern(for: label)
            guard let match = text.firstMatch("\(escaped)[：:]([\\s\\S]*?)(?=<(?:span|a|p)|$)") else { return "" }
            return match[1].strippingHTML.htmlUnescaped.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let type = html.firstMatch("类型[：:][\\s\\S]{0,160}?<a[^>]*>\\s*([^<]+)</a>")?[1]
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let region = html.firstMatch("地区[：:][\\s\\S]{0,160}?<a[^>]*>\\s*([^<]+)</a>")?[1]
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let year = html.firstMatch("年份[：:][\\s\\S]{0,160}?<a[^>]*>\\s*([^<]+)</a>")?[1]
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pBlocks = html.allMatches("<p[^>]*class=[\"'][^\"']*data[^\"']*[\"'][^>]*>([\\s\\S]*?)</p>")
        func blockValue(_ label: String) -> String {
            let escaped = NSRegularExpression.escapedPattern(for: label)
            for block in pBlocks {
                let body = block.count > 1 ? block[1] : ""
                if body.contains(label),
                   let match = body.firstMatch("\(escaped)[：:]([\\s\\S]*)") {
                    var text = match[1].strippingHTML.htmlUnescaped
                        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if let range = text.range(of: "简介") { text = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines) }
                    return text
                }
            }
            return ""
        }
        return (
            type: type,
            region: region,
            year: year,
            actors: blockValue("主演"),
            director: blockValue("导演"),
            updated: blockValue("更新"),
            popularity: blockValue("人气")
        )
    }

    static func parseLines(html: String) -> [VideoLine] {
        var result: [VideoLine] = []
        var seen = Set<String>()
        var currentId = ""
        if let match = html.firstMatch("Iyplayer\\s*=\\s*\\{[^}]*?id\\s*:\\s*[\"']?(\\d+)") {
            currentId = match[1]
        } else if let match = html.firstMatch("Iyplayer\\.id\\s*=\\s*[\"']?(\\d+)") {
            currentId = match[1]
        }

        if let start = html.range(of: "temLineList") {
            let rest = html[start.upperBound...]
            if let arrayStart = rest.range(of: "["),
               let arrayEnd = rest.range(of: "];") {
                let body = String(rest[arrayStart.lowerBound..<arrayEnd.lowerBound]) + "]"
                if let data = body.data(using: .utf8),
                   let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                    for item in items {
                        let rawFile = item["file"] as? String ?? ""
                        let decoded = PlayPageResolver.decode(rawFile)
                        guard decoded.lowercased().hasPrefix("http"), seen.insert(decoded).inserted else { continue }
                        let id = String(describing: item["id"] ?? "")
                        var name = (item["name"] as? String) ?? (item["subTitle"] as? String) ?? ""
                        name = name.htmlUnescaped.trimmingCharacters(in: .whitespacesAndNewlines)
                        if name.isEmpty { name = "第 \(result.count + 1) 集" }
                        result.append(VideoLine(
                            name: name,
                            url: decoded,
                            id: id,
                            current: !currentId.isEmpty && id == currentId
                        ))
                    }
                }
            }
        }

        if result.isEmpty {
            // 兼容旧式简单数组或外部渲染代码
            if let start = html.range(of: "temLineList") {
                let rest = html[start.upperBound...]
                let end = rest.range(of: "];")?.lowerBound ?? rest.endIndex
                let block = String(rest[rest.startIndex..<end])
                for match in block.allMatches("\\{([^{}]*)\\}") {
                    let item = match.count > 1 ? match[1] : ""
                    let file = item.firstMatch("[\"']?file[\"']?\\s*:\\s*[\"']([^\"']+)[\"']")?[1] ?? ""
                    let decoded = PlayPageResolver.decode(file)
                    guard decoded.lowercased().hasPrefix("http"), seen.insert(decoded).inserted else { continue }
                    let id = item.firstMatch("[\"']?id[\"']?\\s*:\\s*[\"']?([^,\"'}\\s]+)")?[1] ?? ""
                    var name = item.firstMatch("[\"']?(?:name|subTitle)[\"']?\\s*:\\s*[\"']([^\"']*)[\"']")?[1] ?? ""
                    name = name.htmlUnescaped.trimmingCharacters(in: .whitespacesAndNewlines)
                    if name.isEmpty { name = "第 \(result.count + 1) 集" }
                    result.append(VideoLine(name: name, url: decoded, id: id, current: !currentId.isEmpty && id == currentId))
                }
            }
        }
        if result.isEmpty, let raw = html.firstMatch("temPlayRenderCode[\\s\\S]{0,300}?url=([^'\"&\\s]+)")?[1] {
            let decoded = PlayPageResolver.decode(raw)
            if decoded.lowercased().hasPrefix("http") {
                result.append(VideoLine(name: "默认线路", url: decoded, id: "0", current: true))
            }
        }
        if !result.contains(where: { $0.current }), var first = result.first {
            first.current = true
            result[0] = first
        }
        return result
    }

    private static func metaContent(_ html: String, key: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: key)
        if let match = html.firstMatch("<meta[^>]*(?:property|name)=[\"']\(escaped)[\"'][^>]*content=[\"']([^\"']+)[\"']") {
            return match[1].htmlUnescaped
        }
        if let match = html.firstMatch("<meta[^>]*content=[\"']([^\"']+)[\"'][^>]*(?:property|name)=[\"']\(escaped)[\"']") {
            return match[1].htmlUnescaped
        }
        return nil
    }

    private static func firstTagContent(_ html: String, tag: String) -> String? {
        html.firstMatch("<\(tag)[^>]*>([\\s\\S]*?)</\(tag)>")?[1]
            .strippingHTML.htmlUnescaped
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanDetailTitle(_ raw: String, fallback: String) -> String {
        var title = raw.strippingHTML.htmlUnescaped
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = title.firstMatch("正在播放《(.+?)》"), match.count > 1 {
            title = match[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for marker in [" - 茶杯狐", "-茶杯狐", "_茶杯狐", "-免费高清", "免费高清在线", " - 1cbh", " - 最新"] {
            if let range = title.range(of: marker) {
                title = String(title[..<range.lowerBound])
            }
        }
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? fallback : String(title.prefix(80))
    }
}

extension String {
    var htmlUnescaped: String {
        var text = self
        let entities: [(String, String)] = [
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " "),
        ]
        for (entity, value) in entities {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        if let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            let ns = text as NSString
            var result = ""
            var last = 0
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
                let hex = ns.substring(with: match.range(at: 1)).lowercased() == "x"
                let number = ns.substring(with: match.range(at: 2))
                if let code = UInt32(number, radix: hex ? 16 : 10), let scalar = UnicodeScalar(code) {
                    result.unicodeScalars.append(scalar)
                }
                last = NSMaxRange(match.range)
            }
            result += ns.substring(from: last)
            text = result
        }
        return text
    }

    var strippingHTML: String {
        replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
