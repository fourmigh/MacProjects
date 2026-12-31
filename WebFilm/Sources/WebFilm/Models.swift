import Foundation

/// 一条视频线路（交给内置播放器）。
struct VideoLine: Identifiable, Equatable {
    var name: String
    var url: String
    var id: String = ""
    var current: Bool = false

    var identity: String { id.isEmpty ? url : id }
    var idValue: String { identity }
}

/// 从站点导航解析出来的栏目，iconKey 用于映射本地图标。
struct NavItem: Identifiable, Equatable {
    var label: String
    var path: String
    var iconKey: String

    var id: String { path }
}

/// 站点搜索结果里的一个候选影片。
struct SiteCandidate: Sendable {
    let videoId: String
    let sid: String
    let title: String
    let quality: String
    let qualityRank: Int
    let pageUrl: String
}

/// 选源结果：candidate 是画质最高的候选；playable=false 时 videoUrl 为空。
struct SitePick: Sendable {
    let candidate: SiteCandidate
    let videoUrl: String?
    let playable: Bool
}
