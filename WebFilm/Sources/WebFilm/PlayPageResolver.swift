import Foundation

/// 不经过 WebView，直接请求播放页 HTML，从 `temLineList` 里解析 m3u8。
enum PlayPageResolver {
    static func resolve(baseUrl: String, videoId: String, sid: String) async -> String? {
        if videoId.isEmpty || sid.isEmpty { return nil }
        let pageUrl = "\(baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/p/\(videoId)/\(sid)/0"
        return await resolve(pageUrl: pageUrl)
    }

    static func resolve(pageUrl: String) async -> String? {
        if pageUrl.isEmpty { return nil }
        guard let url = URL(string: pageUrl),
              let (data, http) = await Http.data(url: url, headers: ["User-Agent": Http.mobileUA]),
              (200...299).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8) else {
            return nil
        }
        return parse(html: html)
    }

    /// 快速验证 m3u8 是否可访问：状态 200/206，且内容是 HLS 清单。
    static func isPlayable(url: String, referer: String) async -> Bool {
        guard let target = URL(string: url) else { return false }
        var headers = ["User-Agent": Http.mobileUA, "Range": "bytes=0-31"]
        if !referer.isEmpty { headers["Referer"] = referer }
        guard let (data, http) = await Http.data(url: target, headers: headers, timeout: 5),
              (200...299).contains(http.statusCode) else {
            return false
        }
        guard let text = String(data: data.prefix(64), encoding: .utf8) else { return false }
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF} \r\n\t"))
        return trimmed.hasPrefix("#EXTM3U")
    }

    static func parse(html: String) -> String? {
        if let startRange = html.range(of: "temLineList") {
            let rest = html[startRange.lowerBound...]
            let endIndex = rest.range(of: "];")?.lowerBound ?? rest.endIndex
            let block = String(rest[startRange.lowerBound..<endIndex])
            if let file = block.firstMatch("\"file\"\\s*:\\s*\"([^\"]+)\"")?[1] {
                let decoded = decode(file)
                if decoded.lowercased().hasPrefix("http") { return decoded }
            }
        }
        if let raw = html.firstMatch("url=([^'\"&\\s]+)")?[1] {
            let url = raw.removingPercentEncoding ?? raw
            if url.lowercased().hasPrefix("http") { return url }
        }
        return nil
    }

    private static func decode(_ raw: String) -> String {
        if raw.isEmpty { return "" }
        var body = raw
        if let range = raw.range(of: "aHR0") {
            body = String(raw[range.lowerBound...])
        }
        guard let data = Data(base64Encoded: body, options: .ignoreUnknownCharacters),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? text
    }
}
