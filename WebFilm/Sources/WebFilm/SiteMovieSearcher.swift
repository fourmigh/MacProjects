import Foundation

/// 通过站点搜索接口，用标题查出影片，并验证 m3u8 是否可访问。
enum SiteMovieSearcher {
    private static let genericPattern =
        "^(HD|HD中字|4K|1080[Pp]|720[Pp]|蓝光|超清|高清|中字|国语|完结|已完结|查看详情|更新至.*|全\\d+集.*)$"
    private static let skipTitlePattern = "(?i)(解说|预告|花絮)"

    /// 选中一部电影：按画质从高到低验证，返回第一个可播放的源。
    static func pick(baseUrl: String, _ titles: [String]) async -> SitePick? {
        var merged: [String: SiteCandidate] = [:]
        var order: [String] = []
        for title in titles where !title.isEmpty {
            let candidates = await searchCandidates(baseUrl: baseUrl, title: title)
            for candidate in candidates {
                let key = "\(candidate.videoId)/\(candidate.sid)"
                if let existing = merged[key] {
                    if candidate.qualityRank > existing.qualityRank {
                        merged[key] = candidate
                    }
                } else {
                    merged[key] = candidate
                    order.append(key)
                }
            }
        }
        if merged.isEmpty { return nil }
        let sorted = order.compactMap { merged[$0] }.sorted { $0.qualityRank > $1.qualityRank }
        for candidate in sorted {
            guard let videoUrl = await PlayPageResolver.resolve(pageUrl: candidate.pageUrl) else { continue }
            if await PlayPageResolver.isPlayable(url: videoUrl, referer: baseUrl) {
                return SitePick(candidate: candidate, videoUrl: videoUrl, playable: true)
            }
        }
        return SitePick(candidate: sorted[0], videoUrl: nil, playable: false)
    }

    static func searchCandidates(baseUrl: String, title: String) async -> [SiteCandidate] {
        if title.isEmpty { return [] }
        var comps = URLComponents(string: "\(baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/public/auto/search1.html")
        comps?.queryItems = [URLQueryItem(name: "keyword", value: title)]
        guard let url = comps?.url else { return [] }
        guard let (data, http) = await Http.data(url: url, headers: ["User-Agent": Http.mobileUA]),
              (200...299).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8) else {
            return []
        }
        return parse(html: html, baseUrl: baseUrl).filter { matches(title: $0.title, query: title) }
    }

    private static func parse(html: String, baseUrl: String) -> [SiteCandidate] {
        var result: [String: SiteCandidate] = [:]
        var order: [String] = []

        for li in html.allMatches("<li[^>]*>([\\s\\S]*?)</li>") {
            let block = li.count > 1 ? li[1] : ""
            guard let href = block.firstMatch("href=\"/v/(\\d+)/(\\d+)") else { continue }
            let videoId = href[1]
            let sid = href[2]
            let title = block.firstMatch("<h3[^>]*class=\"[^\"]*title[^\"]*\"[^>]*>[\\s\\S]*?<a[^>]*>([^<]+)</a>")?[1]
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if title.isEmpty { continue }
            if title.range(of: skipTitlePattern, options: .regularExpression) != nil { continue }
            let quality = block.firstMatch("class=\"[^\"]*pic-text[^\"]*\"[^>]*>\\s*([^<]+)")?[1]
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            add(&result, &order, baseUrl: baseUrl, videoId: videoId, sid: sid, title: title, quality: quality)
        }

        for match in html.allMatches("<a href=\"/v/(\\d+)/(\\d+)\"[^>]*>([\\s\\S]*?)</a>") {
            let videoId = match[1]
            let sid = match[2]
            var text = match[3].replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: "&nbsp;", with: " ")
            text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            if text.range(of: genericPattern, options: .regularExpression) != nil { continue }
            if text.range(of: skipTitlePattern, options: .regularExpression) != nil { continue }
            add(&result, &order, baseUrl: baseUrl, videoId: videoId, sid: sid, title: text, quality: text)
        }
        return order.compactMap { result[$0] }
    }

    private static func add(
        _ result: inout [String: SiteCandidate],
        _ order: inout [String],
        baseUrl: String,
        videoId: String,
        sid: String,
        title: String,
        quality: String
    ) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTitle.isEmpty { return }
        let key = "\(videoId)/\(sid)"
        let rank = qualityRank(quality.isEmpty ? cleanTitle : quality)
        let candidate = SiteCandidate(
            videoId: videoId,
            sid: sid,
            title: cleanTitle,
            quality: quality,
            qualityRank: rank,
            pageUrl: "\(baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/p/\(videoId)/\(sid)/0"
        )
        if let existing = result[key] {
            if rank > existing.qualityRank { result[key] = candidate }
        } else {
            result[key] = candidate
            order.append(key)
        }
    }

    private static func matches(title: String, query: String) -> Bool {
        let q = normalize(query)
        let t = normalize(title)
        if q.isEmpty || t.isEmpty { return false }
        return t == q || t.contains(q) || q.contains(t)
    }

    private static func normalize(_ text: String) -> String {
        var value = text.lowercased()
        value = value.replacingOccurrences(of: "[\\s:：·\\-—_\\[\\]【】()（）]", with: "", options: .regularExpression)
        value = value.replacingOccurrences(
            of: "^(hd|4k|1080p|720p|蓝光|超清|高清|中字)",
            with: "",
            options: .regularExpression
        )
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 画质排序：4K > 1080P/蓝光 > HD > 720P > 标清 > 未知。
    static func qualityRank(_ text: String) -> Int {
        let value = text.uppercased()
        if value.contains("4K") || value.contains("2160") || value.contains("UHD") { return 40 }
        if value.contains("1080") || value.contains("蓝光") || value.contains("BD") { return 30 }
        if value.contains("HD") || value.contains("高清") { return 20 }
        if value.contains("720") { return 15 }
        if value.contains("标清") || value.contains("SD") { return 10 }
        return 0
    }
}
