import Foundation

/// 跨设备同步的一份历史快照。
///
/// `deleted` 是删除标记：条目 key（如 `p:123`）或 `条目key|集key`，
/// 值为删除时间（毫秒）。合并时会丢弃比标记旧的内容，
/// 之后重新观看产生更新的时间会自动恢复，不需要迁移旧数据。
public struct HistorySnapshot: Equatable, Sendable {
    public var entries: [HistoryEntry]
    public var deleted: [String: Int64]
    public var clearedAt: Int64

    public init(
        entries: [HistoryEntry] = [],
        deleted: [String: Int64] = [:],
        clearedAt: Int64 = 0
    ) {
        self.entries = entries
        self.deleted = deleted
        self.clearedAt = clearedAt
    }
}

/// 两端观看历史的合并规则。纯函数：合并结果与 A/B 先后顺序无关，重复合并结果不变。
/// 规则与 Android 版 PlayerKit 的 `HistoryMerge` 保持一致。
///
/// - 条目按 key、集按集 key 取并集；
/// - 每集进度只认真正看过的记录（`p > 0` 或 `d > 0`），按 `t` 新者胜，预填但没看过的集不覆盖进度；
///   集名、URL、m3u8 空值互补，`sources` 按 sid 并集；
/// - 条目当前集、标题、播放器跟随 `at` 较新的一端；
/// - 已有 `series:{id}` 时，另一端残留的 `p:{videoId}` 并进对应集后丢弃；
/// - 删除/清空用时间戳标记（墓碑），比标记旧的内容丢弃，之后重新观看会自动恢复；
/// - 按最近活动时间倒序取前 `maxEntries` 条。
public enum HistoryMerge {

    public static let maxEntries = 100
    private static let episodeSeparator = "|"

    /// 某一集删除标记的 key。
    public static func tombstoneKey(entryKey: String, episodeKey: String) -> String {
        "\(entryKey)\(episodeSeparator)\(episodeKey)"
    }

    public static func merge(a: HistorySnapshot, b: HistorySnapshot) -> HistorySnapshot {
        var deleted: [String: Int64] = [:]
        for (key, value) in a.deleted { deleted[key] = max(value, deleted[key] ?? 0) }
        for (key, value) in b.deleted { deleted[key] = max(value, deleted[key] ?? 0) }
        let clearedAt = max(a.clearedAt, b.clearedAt)

        let mapA = Dictionary(a.entries.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
        let mapB = Dictionary(b.entries.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
        var keys = Set(mapA.keys)
        keys.formUnion(mapB.keys)
        var merged: [HistoryEntry] = []
        for key in keys {
            if let entry = mergeEntry(
                key: key,
                ea: mapA[key],
                eb: mapB[key],
                deleted: deleted,
                clearedAt: clearedAt
            ) {
                merged.append(entry)
            }
        }
        let absorbed = absorbSeries(merged)
        let ordered = absorbed.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.key < rhs.key
        }
        return HistorySnapshot(
            entries: Array(ordered.prefix(maxEntries)),
            deleted: deleted,
            clearedAt: clearedAt
        )
    }

    private static func mergeEntry(
        key: String,
        ea: HistoryEntry?,
        eb: HistoryEntry?,
        deleted: [String: Int64],
        clearedAt: Int64
    ) -> HistoryEntry? {
        let at = max(ea?.updatedAt ?? 0, eb?.updatedAt ?? 0)
        let episodes = mergeEpisodes(
            key: key,
            a: ea?.episodes ?? [:],
            b: eb?.episodes ?? [:],
            deleted: deleted,
            clearedAt: clearedAt
        )
        let cutoff = max(clearedAt, deleted[key] ?? 0)
        if cutoff > 0 && at <= cutoff {
            // 条目本身在清空/删除之前；只有之后重新看过的集才把它带回来
            let latest = episodes.values.map { $0.updatedAt }.max() ?? 0
            if episodes.isEmpty || latest <= cutoff { return nil }
        }
        let newer = pickNewerEntry(ea, eb)
        let older: HistoryEntry? = (newer == ea) ? eb : ea
        var currentKey = newer.episodeKey
        if episodes[currentKey] == nil {
            currentKey = episodes.max { lhs, rhs in
                if lhs.value.updatedAt != rhs.value.updatedAt {
                    return lhs.value.updatedAt < rhs.value.updatedAt
                }
                return lhs.key < rhs.key
            }?.key ?? ""
        }
        let current = episodes[currentKey]
        // 当前集真正看过时，以它的播放器为准（预填记录默认的 web 不覆盖真实选择）
        let watchedPlayer: String? = {
            guard let current, hasProgress(current), !current.lastPlayer.isEmpty else { return nil }
            return current.lastPlayer
        }()
        let fallbackPlayer = newer.lastPlayer.isEmpty ? (current?.lastPlayer ?? "web") : newer.lastPlayer
        return HistoryEntry(
            key: key,
            title: nonEmpty(newer.title, older?.title ?? "", current?.episodeName ?? ""),
            url: nonEmpty(current?.url ?? "", newer.url),
            updatedAt: at,
            episodeName: nonEmpty(current?.episodeName ?? "", newer.episodeName),
            positionMs: current?.positionMs ?? newer.positionMs,
            durationMs: current?.durationMs ?? newer.durationMs,
            episodeKey: currentKey,
            episodes: episodes,
            videoUrl: nonEmpty(current?.videoUrl ?? "", newer.videoUrl),
            lastPlayer: watchedPlayer ?? fallbackPlayer,
            seriesId: newer.seriesId > 0 ? newer.seriesId : (older?.seriesId ?? 0),
            seriesName: nonEmpty(newer.seriesName, older?.seriesName ?? ""),
            seriesOrder: max(ea?.seriesOrder ?? 0, eb?.seriesOrder ?? 0)
        )
    }

    private static func mergeEpisodes(
        key: String,
        a: [String: EpisodeProgress],
        b: [String: EpisodeProgress],
        deleted: [String: Int64],
        clearedAt: Int64
    ) -> [String: EpisodeProgress] {
        var result: [String: EpisodeProgress] = [:]
        var keys = Set(a.keys)
        keys.formUnion(b.keys)
        for epKey in keys.sorted() {
            guard let merged = mergeEpisode(a[epKey], b[epKey]) else { continue }
            let tombstone = deleted[tombstoneKey(entryKey: key, episodeKey: epKey)] ?? 0
            let cutoff = max(clearedAt, tombstone)
            if cutoff > 0 && merged.updatedAt <= cutoff { continue }
            result[epKey] = merged
        }
        return result
    }

    /// 合并同一集的两份记录。
    public static func mergeEpisode(_ pa: EpisodeProgress?, _ pb: EpisodeProgress?) -> EpisodeProgress? {
        guard let pa else { return pb }
        guard let pb else { return pa }
        let newer = pickNewerEpisode(pa, pb)
        let older = newer == pa ? pb : pa
        let aHasProgress = hasProgress(pa)
        let bHasProgress = hasProgress(pb)
        let progress: EpisodeProgress
        if aHasProgress && bHasProgress {
            progress = newer
        } else if aHasProgress {
            progress = pa
        } else if bHasProgress {
            progress = pb
        } else {
            progress = newer
        }
        let updatedAt = (aHasProgress || bHasProgress)
            ? progress.updatedAt
            : max(pa.updatedAt, pb.updatedAt)
        var merged = EpisodeProgress(
            positionMs: progress.positionMs,
            durationMs: progress.durationMs,
            updatedAt: updatedAt,
            episodeName: nonEmpty(newer.episodeName, older.episodeName),
            url: nonEmpty(newer.url, older.url),
            videoUrl: nonEmpty(newer.videoUrl, older.videoUrl),
            lastPlayer: nonEmpty(newer.lastPlayer, older.lastPlayer),
            sources: mergeSources(newer.sources, older.sources),
            order: max(pa.order, pb.order),
            sourceInvalid: newer.sourceInvalid,
            qualityRank: newer.qualityRank > 0 ? newer.qualityRank : older.qualityRank
        )
        merged.sourceInvalid = newer.sourceInvalid
        return merged
    }

    private static func nonEmpty(_ values: String...) -> String {
        for value in values where !value.isEmpty { return value }
        return ""
    }

    private static func hasProgress(_ progress: EpisodeProgress) -> Bool {
        progress.positionMs > 0 || progress.durationMs > 0
    }

    private static func pickNewerEpisode(_ a: EpisodeProgress, _ b: EpisodeProgress) -> EpisodeProgress {
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? a : b }
        if a.positionMs != b.positionMs { return a.positionMs > b.positionMs ? a : b }
        if a.durationMs != b.durationMs { return a.durationMs > b.durationMs ? a : b }
        if a.episodeName != b.episodeName { return a.episodeName > b.episodeName ? a : b }
        if a.url != b.url { return a.url > b.url ? a : b }
        if a.videoUrl != b.videoUrl { return a.videoUrl > b.videoUrl ? a : b }
        if a.lastPlayer != b.lastPlayer { return a.lastPlayer > b.lastPlayer ? a : b }
        if a.order != b.order { return a.order > b.order ? a : b }
        if a.qualityRank != b.qualityRank { return a.qualityRank > b.qualityRank ? a : b }
        if a.sourceInvalid != b.sourceInvalid { return a.sourceInvalid ? a : b }
        return a
    }

    private static func pickNewerEntry(_ a: HistoryEntry?, _ b: HistoryEntry?) -> HistoryEntry {
        guard let a else { return b! }
        guard let b else { return a }
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? a : b }
        if a.episodeKey != b.episodeKey { return a.episodeKey > b.episodeKey ? a : b }
        if a.title != b.title { return a.title > b.title ? a : b }
        if a.url != b.url { return a.url > b.url ? a : b }
        if a.videoUrl != b.videoUrl { return a.videoUrl > b.videoUrl ? a : b }
        if a.lastPlayer != b.lastPlayer { return a.lastPlayer > b.lastPlayer ? a : b }
        if a.episodeName != b.episodeName { return a.episodeName > b.episodeName ? a : b }
        if a.positionMs != b.positionMs { return a.positionMs > b.positionMs ? a : b }
        if a.durationMs != b.durationMs { return a.durationMs > b.durationMs ? a : b }
        if a.seriesId != b.seriesId { return a.seriesId > b.seriesId ? a : b }
        if a.seriesName != b.seriesName { return a.seriesName > b.seriesName ? a : b }
        return a
    }

    private static func mergeSources(
        _ newer: [EpisodeSource],
        _ older: [EpisodeSource]
    ) -> [EpisodeSource] {
        var result: [EpisodeSource] = []
        var seen = Set<String>()
        func keyOf(_ source: EpisodeSource) -> String {
            source.sid.isEmpty ? "url:\(source.videoUrl)" : source.sid
        }
        for source in newer where !source.videoUrl.isEmpty {
            if seen.insert(keyOf(source)).inserted { result.append(source) }
        }
        for source in older where !source.videoUrl.isEmpty {
            if seen.insert(keyOf(source)).inserted { result.append(source) }
        }
        return result
    }

    /// 系列合集归并：合并结果里已有 `series:{id}` 时，
    /// 把其他端残留的、属于该系列集列表的 `p:{videoId}` 并进对应集后丢弃。
    private static func absorbSeries(_ entries: [HistoryEntry]) -> [HistoryEntry] {
        let seriesKeys = entries.filter { $0.key.hasPrefix("series:") }
            .map { $0.key }
            .sorted()
        if seriesKeys.isEmpty { return entries }
        var byKey: [String: HistoryEntry] = [:]
        for entry in entries { byKey[entry.key] = entry }
        var removed = Set<String>()
        for seriesKey in seriesKeys {
            guard var series = byKey[seriesKey] else { continue }
            let legacyKeys = byKey.keys.filter { key in
                key.hasPrefix("p:") && !removed.contains(key)
                    && series.episodes[String(key.dropFirst(2))] != nil
            }
            if legacyKeys.isEmpty { continue }
            var episodes = series.episodes
            var updatedAt = series.updatedAt
            for legacyKey in legacyKeys {
                guard let legacy = byKey.removeValue(forKey: legacyKey) else { continue }
                removed.insert(legacyKey)
                let videoId = String(legacyKey.dropFirst(2))
                let legacyEpisode: EpisodeProgress
                if let current = legacy.episodes[legacy.episodeKey] {
                    legacyEpisode = current
                } else if let latest = legacy.episodes.values.max(by: { lhs, rhs in
                    if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt < rhs.updatedAt }
                    return lhs.episodeName < rhs.episodeName
                }) {
                    legacyEpisode = latest
                } else {
                    legacyEpisode = EpisodeProgress(
                        positionMs: legacy.positionMs,
                        durationMs: legacy.durationMs,
                        updatedAt: legacy.updatedAt
                    )
                }
                var mapped = legacyEpisode
                mapped.episodeName = nonEmpty(legacy.title, legacyEpisode.episodeName)
                mapped.url = nonEmpty(legacyEpisode.url, legacy.url)
                mapped.videoUrl = nonEmpty(legacyEpisode.videoUrl, legacy.videoUrl)
                mapped.lastPlayer = legacy.lastPlayer
                episodes[videoId] = mergeEpisode(episodes[videoId], mapped) ?? mapped
                updatedAt = max(updatedAt, legacy.updatedAt)
            }
            let current = episodes[series.episodeKey]
            series.updatedAt = updatedAt
            series.episodes = episodes
            series.episodeName = nonEmpty(current?.episodeName ?? "", series.episodeName)
            series.positionMs = current?.positionMs ?? series.positionMs
            series.durationMs = current?.durationMs ?? series.durationMs
            series.videoUrl = nonEmpty(current?.videoUrl ?? "", series.videoUrl)
            series.url = nonEmpty(current?.url ?? "", series.url)
            byKey[seriesKey] = series
        }
        return entries.compactMap { byKey[$0.key] }
    }
}
