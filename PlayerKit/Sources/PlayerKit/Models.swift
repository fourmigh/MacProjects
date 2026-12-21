import Foundation

/// 播放方式。rawValue 与 Android 端历史里的 lastPlayer 保持一致。
public enum PlayerType: String, CaseIterable, Sendable {
    case web
    case media3
    case external

    public var storedName: String { rawValue }

    public static func fromStored(_ value: String?) -> PlayerType {
        PlayerType(rawValue: value ?? "") ?? .media3
    }
}

/// 播放列表里的一集。
public struct PlayerEpisode: Identifiable, Equatable, Sendable {
    public let key: String
    public let name: String
    public let url: String
    /// 该集对应的历史条目 key。
    public let historyKey: String

    public var id: String { "\(historyKey)::\(key)" }

    public init(key: String, name: String, url: String, historyKey: String = "") {
        self.key = key
        self.name = name
        self.url = url
        self.historyKey = historyKey
    }
}

/// 一条可用的视频源（线路）。
public struct EpisodeSource: Codable, Equatable, Sendable {
    public var sid: String
    public var videoUrl: String

    public init(sid: String, videoUrl: String) {
        self.sid = sid
        self.videoUrl = videoUrl
    }
}

/// 单集播放进度与可用源。
public struct EpisodeProgress: Codable, Equatable, Sendable {
    public var positionMs: Int64
    public var durationMs: Int64
    public var updatedAt: Int64
    public var episodeName: String
    public var url: String
    public var videoUrl: String
    public var lastPlayer: String
    public var sources: [EpisodeSource]
    /// 系列电影内的上映顺序；普通剧集为 0。
    public var order: Int
    /// 站点源已经验证失效。
    public var sourceInvalid: Bool
    /// 站点画质排序，4K 最高；普通剧集为 0。
    public var qualityRank: Int

    public init(
        positionMs: Int64 = 0,
        durationMs: Int64 = 0,
        updatedAt: Int64 = 0,
        episodeName: String = "",
        url: String = "",
        videoUrl: String = "",
        lastPlayer: String = "web",
        sources: [EpisodeSource] = [],
        order: Int = 0,
        sourceInvalid: Bool = false,
        qualityRank: Int = 0
    ) {
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.updatedAt = updatedAt
        self.episodeName = episodeName
        self.url = url
        self.videoUrl = videoUrl
        self.lastPlayer = lastPlayer
        self.sources = sources
        self.order = order
        self.sourceInvalid = sourceInvalid
        self.qualityRank = qualityRank
    }
}

/// 观看历史条目。key 用于同一影片去重，url 用于继续观看。
public struct HistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public var key: String
    public var title: String
    public var url: String
    public var updatedAt: Int64
    public var episodeName: String
    public var positionMs: Int64
    public var durationMs: Int64
    public var episodeKey: String
    public var episodes: [String: EpisodeProgress]
    public var videoUrl: String
    public var lastPlayer: String
    public var seriesId: Int
    public var seriesName: String
    /// 系列内顺序（按上映顺序），普通条目为 0。
    public var seriesOrder: Int

    public var id: String { key }

    public init(
        key: String,
        title: String,
        url: String,
        updatedAt: Int64,
        episodeName: String = "",
        positionMs: Int64 = 0,
        durationMs: Int64 = 0,
        episodeKey: String = "",
        episodes: [String: EpisodeProgress] = [:],
        videoUrl: String = "",
        lastPlayer: String = "web",
        seriesId: Int = 0,
        seriesName: String = "",
        seriesOrder: Int = 0
    ) {
        self.key = key
        self.title = title
        self.url = url
        self.updatedAt = updatedAt
        self.episodeName = episodeName
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.episodeKey = episodeKey
        self.episodes = episodes
        self.videoUrl = videoUrl
        self.lastPlayer = lastPlayer
        self.seriesId = seriesId
        self.seriesName = seriesName
        self.seriesOrder = seriesOrder
    }
}

/// 预填某部剧时的一条集信息。
public struct EpisodeSeed: Sendable {
    public let id: String
    public let name: String
    public let videoUrl: String

    public init(id: String, name: String, videoUrl: String) {
        self.id = id
        self.name = name
        self.videoUrl = videoUrl
    }
}

/// 系列电影里的一部，写入历史时当作一集。
public struct SeriesMemberSeed: Sendable {
    public let videoId: String
    public let sid: String
    public let title: String
    public let order: Int
    public let pageUrl: String
    public let qualityRank: Int
    public let invalid: Bool
    public let videoUrl: String

    public init(
        videoId: String,
        sid: String,
        title: String,
        order: Int,
        pageUrl: String,
        qualityRank: Int = 0,
        invalid: Bool = false,
        videoUrl: String = ""
    ) {
        self.videoId = videoId
        self.sid = sid
        self.title = title
        self.order = order
        self.pageUrl = pageUrl
        self.qualityRank = qualityRank
        self.invalid = invalid
        self.videoUrl = videoUrl
    }
}

/// 宿主收到「源失效/下载失败」后重新搜索并替换源的请求。
public struct PlayerRepairRequest: Sendable {
    public let historyKey: String
    public let episodeKey: String
    public let title: String
    public let episodeName: String

    public init(historyKey: String, episodeKey: String, title: String, episodeName: String) {
        self.historyKey = historyKey
        self.episodeKey = episodeKey
        self.title = title
        self.episodeName = episodeName
    }
}

public func formatDuration(_ ms: Int64) -> String {
    guard ms > 0 else { return "00:00" }
    let total = Int(ms / 1000)
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 {
        return String(format: "%d:%02d:%02d", h, m, s)
    }
    return String(format: "%02d:%02d", m, s)
}
