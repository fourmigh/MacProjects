import Foundation

/// 观看历史，JSON 存在 Application Support/WebFilm/history.json，最多 MAX_ENTRIES 条。
/// JSON 结构与 Android 端 SharedPreferences 里的结构保持一致。
public final class HistoryStore {
    private let fileURL: URL
    /// 删除标记与清空时间单独存一个文件，history.json 的数组结构保持不变。
    private let syncFileURL: URL
    /// 本地隐藏的历史 key（只隐藏列表，不删除进度，也不参与同步）。
    private let hiddenFileURL: URL
    private let lock = NSLock()
    private static let maxEntries = 100

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!.appendingPathComponent("WebFilm", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.fileURL = base.appendingPathComponent("history.json")
        self.syncFileURL = base.appendingPathComponent("history-sync.json")
        self.hiddenFileURL = base.appendingPathComponent("history-hidden.json")
    }

    // MARK: - 读写

    public func load() -> [HistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return loadUnlocked()
    }

    /// 本地隐藏的历史 key（仅隐藏列表展示，保留全部观看进度）。
    public func hiddenKeys() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return loadHiddenUnlocked()
    }

    /// 只返回未隐藏的历史条目，供历史列表使用。
    public func visibleEntries() -> [HistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        let hidden = loadHiddenUnlocked()
        return loadUnlocked().filter { !hidden.contains($0.key) }
    }

    public func hide(key: String) {
        lock.lock()
        defer { lock.unlock() }
        var keys = loadHiddenUnlocked()
        guard keys.insert(key).inserted else { return }
        saveHiddenUnlocked(keys)
    }

    public func unhide(key: String) {
        lock.lock()
        defer { lock.unlock() }
        var keys = loadHiddenUnlocked()
        guard keys.remove(key) != nil else { return }
        saveHiddenUnlocked(keys)
    }

    /// 隐藏当前全部历史条目（清空历史列表但保留进度）。
    public func hideAll() {
        lock.lock()
        defer { lock.unlock() }
        var keys = loadHiddenUnlocked()
        for entry in loadUnlocked() { keys.insert(entry.key) }
        saveHiddenUnlocked(keys)
    }

    private func loadHiddenUnlocked() -> Set<String> {
        guard let data = try? Data(contentsOf: hiddenFileURL),
              let array = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return []
        }
        return Set(array)
    }

    private func saveHiddenUnlocked(_ keys: Set<String>) {
        guard let data = try? JSONSerialization.data(withJSONObject: keys.sorted(), options: []) else { return }
        try? data.write(to: hiddenFileURL, options: .atomic)
    }

    private func loadUnlocked() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: fileURL),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return parseEntriesArray(array)
    }

    private func parseEntriesArray(_ array: [[String: Any]]) -> [HistoryEntry] {
        var result: [HistoryEntry] = []
        for item in array {
            let url = item["url"] as? String ?? ""
            if url.isEmpty { continue }
            let episodes = normalizeEpisodes(parseEpisodes(item["episodes"] as? [String: Any]))
            var episodeKey = item["episodeKey"] as? String ?? ""
            if episodeKey == "0" {
                let episodeName = item["episode"] as? String ?? ""
                if let byName = episodes.first(where: {
                    $0.key != "0" && !episodeName.isEmpty && $0.value.episodeName == episodeName
                })?.key {
                    episodeKey = byName
                } else if let minKey = episodes.keys
                    .filter({ $0 != "0" })
                    .min(by: { (Int64($0) ?? Int64.max) < (Int64($1) ?? Int64.max) }) {
                    episodeKey = minKey
                }
            }
            result.append(HistoryEntry(
                key: item["key"] as? String ?? url,
                title: item["title"] as? String ?? "未命名",
                url: url,
                updatedAt: int64(item["at"]),
                episodeName: item["episode"] as? String ?? "",
                positionMs: int64(item["position"]),
                durationMs: int64(item["duration"]),
                episodeKey: episodeKey,
                episodes: episodes,
                videoUrl: item["videoUrl"] as? String ?? "",
                lastPlayer: item["lastPlayer"] as? String ?? "web",
                seriesId: int(item["seriesId"]),
                seriesName: item["seriesName"] as? String ?? "",
                seriesOrder: int(item["seriesOrder"])
            ))
        }
        return result
    }

    public func record(_ entry: HistoryEntry) {
        lock.lock()
        defer { lock.unlock() }
        var list = loadUnlocked()
        list.removeAll { $0.key == entry.key }
        list.insert(entry, at: 0)
        saveUnlocked(Array(list.prefix(Self.maxEntries)))
    }

    /// 只更新进度，保留标题、URL 等已有信息。
    public func updateProgress(
        key: String,
        episodeKey: String,
        episodeName: String,
        positionMs: Int64,
        durationMs: Int64,
        videoUrl: String = "",
        url: String = ""
    ) {
        lock.lock()
        defer { lock.unlock() }
        var list = loadUnlocked()
        guard let index = list.firstIndex(where: { $0.key == key }) else { return }
        let current = list[index]
        let targetKey = resolveEpisodeKey(current, episodeKey, episodeName)
        let existing = current.episodes[targetKey] ?? current.episodes[episodeKey]
        let nextEpisode: String
        if current.key.hasPrefix("series:"), let name = existing?.episodeName, !name.isEmpty {
            nextEpisode = name
        } else if !episodeName.isEmpty {
            nextEpisode = episodeName
        } else if let name = existing?.episodeName, !name.isEmpty {
            nextEpisode = name
        } else if current.episodeKey == targetKey {
            nextEpisode = current.episodeName
        } else {
            nextEpisode = ""
        }
        if current.episodeKey == targetKey &&
            current.positionMs == positionMs &&
            current.durationMs == durationMs &&
            current.episodeName == nextEpisode &&
            (videoUrl.isEmpty || current.videoUrl == videoUrl) {
            return
        }
        let now = nowMs()
        let progress = EpisodeProgress(
            positionMs: positionMs,
            durationMs: durationMs,
            updatedAt: now,
            episodeName: nextEpisode,
            url: url.isEmpty ? (existing?.url ?? "") : url,
            videoUrl: videoUrl.isEmpty ? (existing?.videoUrl ?? "") : videoUrl,
            lastPlayer: current.lastPlayer,
            sources: existing?.sources ?? [],
            order: existing?.order ?? 0,
            sourceInvalid: existing?.sourceInvalid ?? false,
            qualityRank: existing?.qualityRank ?? 0
        )
        var episodes = current.episodes
        if targetKey != episodeKey { episodes.removeValue(forKey: episodeKey) }
        episodes[targetKey] = progress
        list[index] = HistoryEntry(
            key: current.key,
            title: current.title,
            url: current.url,
            updatedAt: now,
            episodeName: nextEpisode,
            positionMs: positionMs,
            durationMs: durationMs,
            episodeKey: targetKey,
            episodes: episodes,
            videoUrl: videoUrl.isEmpty ? current.videoUrl : videoUrl,
            lastPlayer: current.lastPlayer,
            seriesId: current.seriesId,
            seriesName: current.seriesName,
            seriesOrder: current.seriesOrder
        )
        saveUnlocked(list)
    }

    /// 把旧的默认选集 `0` 合并到实际的第一集，避免出现两条「第01集」。
    private func normalizeEpisodes(_ episodes: [String: EpisodeProgress]) -> [String: EpisodeProgress] {
        guard let zero = episodes["0"] else { return episodes }
        let targetKey: String
        if let byName = episodes.first(where: {
            $0.key != "0" && !zero.episodeName.isEmpty && $0.value.episodeName == zero.episodeName
        })?.key {
            targetKey = byName
        } else if let minKey = episodes.keys
            .filter({ $0 != "0" })
            .min(by: { (Int64($0) ?? Int64.max) < (Int64($1) ?? Int64.max) }) {
            targetKey = minKey
        } else {
            return episodes
        }
        guard let target = episodes[targetKey] else { return episodes }
        let zeroIsNewer = zero.updatedAt > target.updatedAt
        var merged = target
        merged.positionMs = zeroIsNewer ? zero.positionMs : target.positionMs
        merged.durationMs = zeroIsNewer ? zero.durationMs : target.durationMs
        merged.updatedAt = max(zero.updatedAt, target.updatedAt)
        merged.url = target.url.isEmpty ? zero.url : target.url
        merged.videoUrl = target.videoUrl.isEmpty ? zero.videoUrl : target.videoUrl
        merged.lastPlayer = zeroIsNewer ? zero.lastPlayer : target.lastPlayer
        var result = episodes
        result.removeValue(forKey: "0")
        result[targetKey] = merged
        return result
    }

    /// `0` 是站点默认选集，映射到实际的第一集，避免出现两个「第01集」。
    private func resolveEpisodeKey(
        _ entry: HistoryEntry,
        _ episodeKey: String,
        _ episodeName: String
    ) -> String {
        if episodeKey != "0" { return episodeKey }
        if let byName = entry.episodes.first(where: {
            $0.key != "0" && !episodeName.isEmpty && $0.value.episodeName == episodeName
        })?.key {
            return byName
        }
        if let minKey = entry.episodes.keys
            .filter({ $0 != "0" })
            .min(by: { (Int64($0) ?? Int64.max) < (Int64($1) ?? Int64.max) }) {
            return minKey
        }
        return episodeKey
    }

    /// 预填整部剧的集。当前线路的每一条都会写入，已存在的集保留进度。
    public func seedEpisodes(
        key: String,
        title: String,
        pageUrl: String,
        sid: String,
        seeds: [EpisodeSeed]
    ) {
        if seeds.isEmpty { return }
        lock.lock()
        defer { lock.unlock() }
        var list = loadUnlocked()
        let index = list.firstIndex(where: { $0.key == key })
        let now = nowMs()
        let current: HistoryEntry
        if let index {
            current = list[index]
        } else {
            current = HistoryEntry(
                key: key,
                title: title.isEmpty ? "未命名" : title,
                url: pageUrl,
                updatedAt: now
            )
        }
        var episodes = current.episodes
        for seed in seeds {
            let byNameKey = episodes.first(where: {
                $0.value.episodeName == seed.name && $0.key != seed.id
            })?.key
            var existing = episodes[seed.id]
            if existing == nil, let byNameKey, let old = episodes.removeValue(forKey: byNameKey) {
                existing = old
            }
            let source = EpisodeSource(sid: sid, videoUrl: seed.videoUrl)
            var sources = (existing?.sources ?? []) + [source]
            sources = sources.filter { !$0.videoUrl.isEmpty }
            var seenSid = Set<String>()
            sources = sources.filter { seenSid.insert($0.sid).inserted }
            // 新预填、没看过的集 updatedAt 写 0，避免同步时盖掉另一端的真实进度。
            var progress = existing ?? EpisodeProgress(positionMs: 0, durationMs: 0, updatedAt: 0)
            progress.episodeName = seed.name
            progress.url = buildEpisodeUrl(pageUrl, seed.id)
            progress.videoUrl = seed.videoUrl.isEmpty ? (existing?.videoUrl ?? "") : seed.videoUrl
            progress.sources = sources
            episodes[seed.id] = progress
        }
        var updated = current
        if !title.isEmpty { updated.title = title }
        if !pageUrl.isEmpty { updated.url = pageUrl }
        updated.episodes = episodes
        if let index {
            list[index] = updated
        } else {
            list.insert(updated, at: 0)
        }
        saveUnlocked(Array(list.prefix(Self.maxEntries)))
    }

    public func progressOf(key: String, episodeKey: String) -> EpisodeProgress? {
        load().first(where: { $0.key == key })?.episodes[episodeKey]
    }

    /// 播放列表切集：只更新当前集指针和顺序，不改已有进度。
    public func setCurrentEpisode(key: String, episodeKey: String, episodeName: String) {
        lock.lock()
        defer { lock.unlock() }
        var list = loadUnlocked()
        guard let index = list.firstIndex(where: { $0.key == key }) else { return }
        let current = list[index]
        let targetKey = resolveEpisodeKey(current, episodeKey, episodeName)
        let existing = current.episodes[targetKey] ?? current.episodes[episodeKey]
        var episodes = current.episodes
        if existing == nil {
            episodes[targetKey] = EpisodeProgress(
                positionMs: 0,
                durationMs: 0,
                updatedAt: nowMs(),
                episodeName: episodeName,
                url: current.url,
                videoUrl: current.videoUrl,
                lastPlayer: current.lastPlayer
            )
        } else if !episodeName.isEmpty, existing?.episodeName != episodeName, var ep = existing {
            ep.episodeName = episodeName
            episodes[targetKey] = ep
        }
        guard let target = episodes[targetKey] else { return }
        if current.episodeKey == targetKey &&
            current.episodeName == target.episodeName &&
            current.videoUrl == target.videoUrl &&
            current.url == target.url {
            return
        }
        var next = current
        next.episodeKey = targetKey
        next.episodeName = target.episodeName.isEmpty ? episodeName : target.episodeName
        next.url = target.url.isEmpty ? current.url : target.url
        next.updatedAt = nowMs()
        next.positionMs = target.positionMs
        next.durationMs = target.durationMs
        next.videoUrl = target.videoUrl.isEmpty ? current.videoUrl : target.videoUrl
        next.episodes = episodes
        list[index] = next
        saveUnlocked(list)
    }

    /// 更新上次播放页地址、集名和集标识，保留已有进度。
    public func updatePage(key: String, url: String, episodeKey: String, episodeName: String) {
        lock.lock()
        defer { lock.unlock() }
        var list = loadUnlocked()
        guard let index = list.firstIndex(where: { $0.key == key }) else { return }
        let current = list[index]
        let targetKey = resolveEpisodeKey(current, episodeKey, episodeName)
        let existing = current.episodes[targetKey] ?? current.episodes[episodeKey]
        var episode = existing ?? EpisodeProgress()
        episode.episodeName = episodeName
        episode.url = url
        if current.url == url &&
            current.episodeKey == targetKey &&
            current.episodeName == episodeName &&
            existing?.url == url {
            return
        }
        var episodes = current.episodes
        if targetKey != episodeKey { episodes.removeValue(forKey: episodeKey) }
        episodes[targetKey] = episode
        var next = current
        next.url = url
        next.episodeKey = targetKey
        next.episodeName = episodeName
        next.updatedAt = nowMs()
        next.episodes = episodes
        list[index] = next
        saveUnlocked(list)
    }

    public func setLastPlayer(key: String, player: String) {
        lock.lock()
        defer { lock.unlock() }
        var list = loadUnlocked()
        guard let index = list.firstIndex(where: { $0.key == key }) else { return }
        let current = list[index]
        if current.lastPlayer == player { return }
        let targetKey = resolveEpisodeKey(current, current.episodeKey, current.episodeName)
        var next = current
        next.lastPlayer = player
        var updatedEpisodes: [String: EpisodeProgress] = [:]
        for (epKey, progress) in current.episodes {
            var copy = progress
            if epKey == targetKey { copy.lastPlayer = player }
            updatedEpisodes[epKey] = copy
        }
        next.episodes = updatedEpisodes
        list[index] = next
        saveUnlocked(list)
    }

    /// 保存某集的 m3u8，供历史直接打开。
    public func setVideoUrl(key: String, videoUrl: String, episodeKey: String = "") {
        if videoUrl.isEmpty { return }
        lock.lock()
        defer { lock.unlock() }
        var list = loadUnlocked()
        guard let index = list.firstIndex(where: { $0.key == key }) else { return }
        let current = list[index]
        let targetKey = episodeKey.isEmpty
            ? resolveEpisodeKey(current, current.episodeKey, current.episodeName)
            : resolveEpisodeKey(current, episodeKey, "")
        let episode = current.episodes[targetKey].map { ep -> EpisodeProgress in
            var copy = ep
            copy.videoUrl = videoUrl
            return copy
        }
        if current.videoUrl == videoUrl &&
            (targetKey != current.episodeKey || episode?.videoUrl == videoUrl) {
            return
        }
        var next = current
        next.videoUrl = videoUrl
        if let episode {
            var episodes = current.episodes
            episodes[targetKey] = episode
            next.episodes = episodes
        }
        list[index] = next
        saveUnlocked(list)
    }

    /// 系列预填 m3u8：只在还没有视频地址时写入。
    public func fillVideoUrl(key: String, videoUrl: String, episodeKey: String = "") {
        if videoUrl.isEmpty { return }
        lock.lock()
        defer { lock.unlock() }
        var list = loadUnlocked()
        guard let index = list.firstIndex(where: { $0.key == key }) else { return }
        let current = list[index]
        let targetKey = episodeKey.isEmpty
            ? resolveEpisodeKey(current, current.episodeKey, current.episodeName)
            : resolveEpisodeKey(current, episodeKey, "")
        let episode = current.episodes[targetKey]
        if let episode, !episode.videoUrl.isEmpty { return }
        if episode == nil && !current.videoUrl.isEmpty { return }
        var updated = episode ?? EpisodeProgress()
        updated.videoUrl = videoUrl
        updated.url = (episode?.url ?? "").isEmpty ? current.url : (episode?.url ?? "")
        updated.episodeName = (episode?.episodeName ?? "").isEmpty ? current.title : (episode?.episodeName ?? "")
        var next = current
        if next.videoUrl.isEmpty { next.videoUrl = videoUrl }
        var episodes = current.episodes
        episodes[targetKey] = updated
        next.episodes = episodes
        list[index] = next
        saveUnlocked(list)
    }

    /// 删除整部剧：写条目级墓碑，防止被另一端的旧记录带回来。
    public func remove(key: String) {
        lock.lock()
        defer { lock.unlock() }
        saveUnlocked(loadUnlocked().filter { $0.key != key })
        var hidden = loadHiddenUnlocked()
        if hidden.remove(key) != nil { saveHiddenUnlocked(hidden) }
        addTombstoneUnlocked(key)
    }

    public func setSeries(key: String, seriesId: Int, seriesName: String, seriesOrder: Int = 0) {
        if seriesId <= 0 { return }
        lock.lock()
        defer { lock.unlock() }
        var list = loadUnlocked()
        guard let index = list.firstIndex(where: { $0.key == key }) else { return }
        if list[index].seriesId == seriesId &&
            list[index].seriesName == seriesName &&
            list[index].seriesOrder == seriesOrder {
            return
        }
        list[index].seriesId = seriesId
        list[index].seriesName = seriesName
        list[index].seriesOrder = seriesOrder
        saveUnlocked(list)
    }

    /// 把一个系列合并成一条历史，每部电影是 episodes 里的一集（key = videoId）。
    public func upsertSeriesEntry(
        seriesId: Int,
        seriesName: String,
        members: [SeriesMemberSeed],
        watchedKey: String = "",
        watchedTargetVideoId: String = ""
    ) -> String {
        let seriesKey = "series:\(seriesId)"
        lock.lock()
        defer { lock.unlock() }
        let list = loadUnlocked()
        let memberIds = Set(members.map { $0.videoId })
        let legacy = list.filter { entry in
            entry.key != seriesKey && (
                entry.seriesId == seriesId ||
                (entry.key.hasPrefix("p:") && memberIds.contains(String(entry.key.dropFirst(2)))) ||
                (!watchedKey.isEmpty && entry.key == watchedKey)
            )
        }
        let existingSeries = list.first(where: { $0.key == seriesKey })

        var absorbed: [String: EpisodeProgress] = [:]
        var absorbedOrder: [String] = []
        existingSeries?.episodes.forEach { key, value in
            absorbed[key] = value
            absorbedOrder.append(key)
        }
        for entry in legacy {
            let videoId: String
            if entry.key == watchedKey && !watchedTargetVideoId.isEmpty {
                videoId = watchedTargetVideoId
            } else {
                videoId = String(entry.key.dropFirst(2))
            }
            if videoId.isEmpty || videoId == entry.key { continue }
            let episode: EpisodeProgress
            if let ep = entry.episodes[entry.episodeKey] {
                episode = ep
            } else if let maxEp = entry.episodes.values.max(by: { $0.updatedAt < $1.updatedAt }) {
                episode = maxEp
            } else {
                episode = EpisodeProgress(
                    positionMs: entry.positionMs,
                    durationMs: entry.durationMs,
                    updatedAt: entry.updatedAt
                )
            }
            var mapped = episode
            mapped.episodeName = entry.title.isEmpty ? episode.episodeName : entry.title
            mapped.url = episode.url.isEmpty ? entry.url : episode.url
            mapped.videoUrl = episode.videoUrl.isEmpty ? entry.videoUrl : episode.videoUrl
            mapped.lastPlayer = entry.lastPlayer
            absorbed[videoId] = mergeEpisode(absorbed[videoId], mapped)
            if !absorbedOrder.contains(videoId) { absorbedOrder.append(videoId) }
        }

        var episodes: [String: EpisodeProgress] = [:]
        for (index, member) in members.enumerated() {
            let existing = absorbed.removeValue(forKey: member.videoId)
            let keepExisting = !(existing?.videoUrl.isEmpty ?? true)
            var ep = existing ?? EpisodeProgress()
            ep.episodeName = (existing?.episodeName ?? "").isEmpty ? member.title : (existing?.episodeName ?? "")
            ep.url = (existing?.url ?? "").isEmpty ? member.pageUrl : (existing?.url ?? "")
            ep.videoUrl = keepExisting ? (existing?.videoUrl ?? "") : member.videoUrl
            ep.lastPlayer = existing?.lastPlayer ?? "web"
            ep.order = index
            ep.sourceInvalid = keepExisting ? (existing?.sourceInvalid ?? false) : member.invalid
            ep.qualityRank = member.qualityRank > 0 ? member.qualityRank : (existing?.qualityRank ?? 0)
            episodes[member.videoId] = ep
        }
        let leftoverKeys = absorbedOrder.filter { absorbed[$0] != nil } + absorbed.keys.filter { !absorbedOrder.contains($0) }
        for (index, videoId) in leftoverKeys.enumerated() {
            guard var ep = absorbed[videoId] else { continue }
            ep.order = members.count + index
            episodes[videoId] = ep
        }

        let watchedVideoId: String? = {
            let candidate = watchedTargetVideoId.isEmpty
                ? String(watchedKey.dropFirst(2))
                : watchedTargetVideoId
            if watchedKey.hasPrefix("p:"), episodes[candidate] != nil { return candidate }
            return nil
        }()
        let watchedEntry = legacy.first(where: { $0.key == watchedKey })
            ?? legacy.max(by: { $0.updatedAt < $1.updatedAt })
        var currentId = ""
        if let watchedVideoId {
            currentId = watchedVideoId
        }
        if currentId.isEmpty, let watchedEntry {
            let candidate = String(watchedEntry.key.dropFirst(2))
            if episodes[candidate] != nil { currentId = candidate }
        }
        if currentId.isEmpty, let seriesKey = existingSeries?.episodeKey, episodes[seriesKey] != nil {
            currentId = seriesKey
        }
        if currentId.isEmpty {
            currentId = episodes.keys.first ?? ""
        }
        let currentEpisode = episodes[currentId]
        let updatedAt = max(
            existingSeries?.updatedAt ?? 0,
            legacy.map { $0.updatedAt }.max() ?? 0
        )
        let entry = HistoryEntry(
            key: seriesKey,
            title: seriesName.isEmpty
                ? (existingSeries?.title ?? watchedEntry?.title ?? "")
                : seriesName,
            url: currentEpisode?.url ?? "",
            updatedAt: updatedAt,
            episodeName: currentEpisode?.episodeName ?? "",
            positionMs: currentEpisode?.positionMs ?? 0,
            durationMs: currentEpisode?.durationMs ?? 0,
            episodeKey: currentId,
            episodes: episodes,
            videoUrl: currentEpisode?.videoUrl ?? "",
            lastPlayer: watchedEntry?.lastPlayer ?? existingSeries?.lastPlayer ?? "web",
            seriesId: seriesId,
            seriesName: seriesName.isEmpty ? (existingSeries?.seriesName ?? "") : seriesName
        )

        let legacyKeys = Set(legacy.map { $0.key })
        var rest = list.filter { $0.key != seriesKey && !legacyKeys.contains($0.key) }
        let insertIndex: Int
        if existingSeries != nil,
           let oldIndex = list.firstIndex(where: { $0.key == seriesKey }) {
            insertIndex = min(oldIndex, rest.count)
        } else {
            insertIndex = 0
        }
        rest.insert(entry, at: insertIndex)
        saveUnlocked(Array(rest.prefix(Self.maxEntries)))
        return seriesKey
    }

    private func mergeEpisode(_ old: EpisodeProgress?, _ new: EpisodeProgress) -> EpisodeProgress {
        guard let old else { return new }
        let newIsNewer = new.updatedAt >= old.updatedAt
        var newer = newIsNewer ? new : old
        let older = newIsNewer ? old : new
        if newer.episodeName.isEmpty { newer.episodeName = older.episodeName }
        if newer.url.isEmpty { newer.url = older.url }
        if newer.videoUrl.isEmpty { newer.videoUrl = older.videoUrl }
        if newer.lastPlayer.isEmpty { newer.lastPlayer = older.lastPlayer }
        var seen = Set<String>()
        newer.sources = (newer.sources + older.sources).filter { seen.insert($0.sid).inserted }
        newer.order = max(old.order, new.order)
        return newer
    }

    /// 删除某一集；删到最后一集时整部剧一起删除。
    public func removeEpisode(key: String, episodeKey: String) {
        lock.lock()
        defer { lock.unlock() }
        var list = loadUnlocked()
        guard let index = list.firstIndex(where: { $0.key == key }) else { return }
        let current = list[index]
        var episodes = current.episodes
        episodes.removeValue(forKey: episodeKey)
        let now = nowMs()
        if episodes.isEmpty {
            list.remove(at: index)
            saveUnlocked(list)
            addTombstoneUnlocked(key, at: now)
            addTombstoneUnlocked(HistoryMerge.tombstoneKey(entryKey: key, episodeKey: episodeKey), at: now)
            return
        }
        let nextCurrentKey: String
        if current.episodeKey == episodeKey {
            nextCurrentKey = episodes.max(by: { $0.value.updatedAt < $1.value.updatedAt })?.key ?? ""
        } else {
            nextCurrentKey = current.episodeKey
        }
        let next = episodes[nextCurrentKey]
        var entry = current
        entry.episodes = episodes
        entry.episodeKey = nextCurrentKey
        entry.episodeName = next?.episodeName ?? ""
        entry.positionMs = next?.positionMs ?? 0
        entry.durationMs = next?.durationMs ?? 0
        entry.videoUrl = next?.videoUrl ?? ""
        entry.updatedAt = next?.updatedAt ?? current.updatedAt
        list[index] = entry
        saveUnlocked(list)
        addTombstoneUnlocked(HistoryMerge.tombstoneKey(entryKey: key, episodeKey: episodeKey), at: now)
    }

    /// 把某一集替换成新的站点源，保留观看进度。
    @discardableResult
    public func replaceEpisodeSource(
        key: String,
        oldEpisodeKey: String,
        newEpisodeKey: String,
        pageUrl: String,
        videoUrl: String,
        episodeName: String,
        order: Int,
        qualityRank: Int,
        invalid: Bool
    ) -> Bool {
        if newEpisodeKey.isEmpty { return false }
        lock.lock()
        defer { lock.unlock() }
        var list = loadUnlocked()
        guard let index = list.firstIndex(where: { $0.key == key }) else { return false }
        let current = list[index]
        var episode = current.episodes[oldEpisodeKey]
            ?? current.episodes[newEpisodeKey]
            ?? EpisodeProgress()
        if !episodeName.isEmpty { episode.episodeName = episodeName }
        if !pageUrl.isEmpty { episode.url = pageUrl }
        episode.videoUrl = videoUrl
        episode.order = order
        episode.qualityRank = qualityRank
        episode.sourceInvalid = invalid
        episode.updatedAt = nowMs()
        var episodes = current.episodes
        episodes.removeValue(forKey: oldEpisodeKey)
        episodes[newEpisodeKey] = episode
        let currentChanged = current.episodeKey == oldEpisodeKey || current.episodeKey == newEpisodeKey
        var next = current
        if current.url == episode.url || current.url.isEmpty {
            next.url = pageUrl.isEmpty ? current.url : pageUrl
        }
        if currentChanged {
            next.episodeKey = newEpisodeKey
            next.positionMs = episode.positionMs
            next.durationMs = episode.durationMs
            next.videoUrl = videoUrl
            next.updatedAt = episode.updatedAt
        }
        next.episodes = episodes
        list[index] = next
        saveUnlocked(list)
        // 旧集 key 已被新源替代：写墓碑，避免另一端把失效的旧集合并回来。
        if !oldEpisodeKey.isEmpty && oldEpisodeKey != newEpisodeKey {
            addTombstoneUnlocked(HistoryMerge.tombstoneKey(entryKey: key, episodeKey: oldEpisodeKey), at: episode.updatedAt)
        }
        return true
    }

    public func setEpisodeInvalid(key: String, episodeKey: String, invalid: Bool) {
        lock.lock()
        defer { lock.unlock() }
        var list = loadUnlocked()
        guard let index = list.firstIndex(where: { $0.key == key }),
              var episode = list[index].episodes[episodeKey] else { return }
        if episode.sourceInvalid == invalid { return }
        episode.sourceInvalid = invalid
        list[index].episodes[episodeKey] = episode
        saveUnlocked(list)
    }

    /// 清空历史：记下清空时间，比它旧的另一端记录不会再被合并回来。
    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
        try? FileManager.default.removeItem(at: hiddenFileURL)
        saveSyncMetaUnlocked(deleted: [:], clearedAt: nowMs())
    }

    // MARK: - 同步

    /// 当前历史的完整快照（条目 + 墓碑 + 清空时间）。
    public func snapshot() -> HistorySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshotUnlocked()
    }

    /// 与另一端快照合并：结果写回本地并返回。
    public func mergeRemote(_ remote: HistorySnapshot) -> HistorySnapshot {
        lock.lock()
        defer { lock.unlock() }
        let merged = HistoryMerge.merge(a: snapshotUnlocked(), b: remote)
        saveUnlocked(merged.entries)
        saveSyncMetaUnlocked(deleted: merged.deleted, clearedAt: merged.clearedAt)
        return merged
    }

    /// 解析同步快照 JSON；格式与 Android 端一致。
    public func decodeSnapshot(from data: Data) -> HistorySnapshot? {
        guard !data.isEmpty else { return nil }
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let array = root as? [[String: Any]] {
            lock.lock()
            defer { lock.unlock() }
            return HistorySnapshot(entries: parseEntriesArray(array))
        }
        guard let object = root as? [String: Any] else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let entries = parseEntriesArray(object["history"] as? [[String: Any]] ?? [])
        var deleted: [String: Int64] = [:]
        if let rawDeleted = object["deleted"] as? [String: Any] {
            for (key, value) in rawDeleted {
                deleted[key] = int64(value)
            }
        }
        return HistorySnapshot(
            entries: entries,
            deleted: deleted,
            clearedAt: int64(object["clearedAt"])
        )
    }

    /// 编码同步快照 JSON：条目字段与 history.json 相同，外面带 format/version/deleted/clearedAt。
    public func encodeSnapshot(_ snapshot: HistorySnapshot) -> Data {
        lock.lock()
        defer { lock.unlock() }
        let payload: [String: Any] = [
            "format": "webfilm-history",
            "version": 1,
            "clearedAt": snapshot.clearedAt,
            "deleted": snapshot.deleted,
            "history": entriesJson(snapshot.entries),
        ]
        return (try? JSONSerialization.data(withJSONObject: payload, options: [])) ?? Data()
    }

    private func snapshotUnlocked() -> HistorySnapshot {
        let meta = loadSyncMetaUnlocked()
        return HistorySnapshot(
            entries: loadUnlocked(),
            deleted: meta.deleted,
            clearedAt: meta.clearedAt
        )
    }

    private func loadSyncMetaUnlocked() -> (deleted: [String: Int64], clearedAt: Int64) {
        guard let data = try? Data(contentsOf: syncFileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([:], 0)
        }
        var deleted: [String: Int64] = [:]
        if let raw = object["deleted"] as? [String: Any] {
            for (key, value) in raw {
                deleted[key] = int64(value)
            }
        }
        return (deleted, int64(object["clearedAt"]))
    }

    private func saveSyncMetaUnlocked(deleted: [String: Int64], clearedAt: Int64) {
        let payload: [String: Any] = ["clearedAt": clearedAt, "deleted": deleted]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []) else { return }
        try? data.write(to: syncFileURL, options: .atomic)
    }

    private func addTombstoneUnlocked(_ key: String, at time: Int64? = nil) {
        var meta = loadSyncMetaUnlocked()
        let now = time ?? nowMs()
        meta.deleted[key] = max(now, meta.deleted[key] ?? 0)
        saveSyncMetaUnlocked(deleted: meta.deleted, clearedAt: meta.clearedAt)
    }

    // MARK: - JSON 序列化

    private func buildEpisodeUrl(_ pageUrl: String, _ episodeId: String) -> String {
        pageUrl.replacingOccurrences(
            of: "/p/(\\d+)/(\\d+)/(\\d+)",
            with: "/p/$1/$2/\(episodeId)",
            options: .regularExpression
        )
    }

    private func parseEpisodes(_ json: [String: Any]?) -> [String: EpisodeProgress] {
        guard let json else { return [:] }
        var result: [String: EpisodeProgress] = [:]
        for (key, raw) in json {
            guard let item = raw as? [String: Any] else { continue }
            result[key] = EpisodeProgress(
                positionMs: int64(item["p"]),
                durationMs: int64(item["d"]),
                updatedAt: int64(item["t"]),
                episodeName: item["name"] as? String ?? "",
                url: item["url"] as? String ?? "",
                videoUrl: item["video"] as? String ?? "",
                lastPlayer: item["player"] as? String ?? "web",
                sources: parseSources(item["sources"] as? [[String: Any]]),
                order: int(item["o"]),
                sourceInvalid: item["bad"] as? Bool ?? false,
                qualityRank: int(item["q"])
            )
        }
        return result
    }

    private func parseSources(_ json: [[String: Any]]?) -> [EpisodeSource] {
        guard let json else { return [] }
        return json.compactMap { item in
            let videoUrl = item["video"] as? String ?? ""
            if videoUrl.isEmpty { return nil }
            return EpisodeSource(sid: item["sid"] as? String ?? "", videoUrl: videoUrl)
        }
    }

    private func episodesToJson(_ episodes: [String: EpisodeProgress]) -> [String: Any] {
        var json: [String: Any] = [:]
        for (key, progress) in episodes {
            var item: [String: Any] = [
                "p": progress.positionMs,
                "d": progress.durationMs,
                "t": progress.updatedAt,
                "name": progress.episodeName,
                "url": progress.url,
                "video": progress.videoUrl,
                "player": progress.lastPlayer,
                "o": progress.order,
                "bad": progress.sourceInvalid,
                "q": progress.qualityRank,
            ]
            if !progress.sources.isEmpty {
                item["sources"] = progress.sources.map { ["sid": $0.sid, "video": $0.videoUrl] }
            }
            json[key] = item
        }
        return json
    }

    private func entriesJson(_ entries: [HistoryEntry]) -> [[String: Any]] {
        entries.map { entry in
            [
                "key": entry.key,
                "title": entry.title,
                "url": entry.url,
                "at": entry.updatedAt,
                "episode": entry.episodeName,
                "position": entry.positionMs,
                "duration": entry.durationMs,
                "episodeKey": entry.episodeKey,
                "episodes": episodesToJson(entry.episodes),
                "videoUrl": entry.videoUrl,
                "lastPlayer": entry.lastPlayer,
                "seriesId": entry.seriesId,
                "seriesName": entry.seriesName,
                "seriesOrder": entry.seriesOrder,
            ]
        }
    }

    private func saveUnlocked(_ entries: [HistoryEntry]) {
        guard let data = try? JSONSerialization.data(withJSONObject: entriesJson(entries), options: []) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private func int64(_ value: Any?) -> Int64 {
        if let n = value as? NSNumber { return n.int64Value }
        if let s = value as? String, let v = Int64(s) { return v }
        return 0
    }

    private func int(_ value: Any?) -> Int {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String, let v = Int(s) { return v }
        return 0
    }
}
