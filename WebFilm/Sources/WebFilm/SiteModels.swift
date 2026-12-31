import Foundation

/// 原生列表/网格中的一张影片卡片（从站点 HTML 提取，与网页布局解耦）。
struct SiteVideoCard: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let posterUrl: String?
    let quality: String
    let videoId: String
    let sid: String
    let pageUrl: String

    init(videoId: String, sid: String, title: String, posterUrl: String?, quality: String, baseUrl: String) {
        self.id = "\(videoId)/\(sid)"
        self.videoId = videoId
        self.sid = sid
        self.title = title
        self.posterUrl = posterUrl
        self.quality = quality
        let root = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.pageUrl = "\(root)/p/\(videoId)/\(sid)/0"
    }
}

/// 原生详情页数据：标题、海报、简介与选集/线路。
struct SiteDetail: Equatable, Sendable {
    let pageUrl: String
    let videoId: String
    let sid: String
    let title: String
    let posterUrl: String?
    let summary: String
    let score: String
    let type: String
    let region: String
    let year: String
    let actors: String
    let director: String
    let updated: String
    let popularity: String
    let lines: [VideoLine]
}

/// 原生浏览路由。
enum SiteRoute: Equatable {
    case home
    case category(path: String, title: String)
    case search(keyword: String)
    case detail(card: SiteVideoCard)
}
