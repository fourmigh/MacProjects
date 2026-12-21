import Foundation
import Combine

/// 下载任务状态（供播放器等待页/历史面板使用）。
public enum DownloadStatus: Equatable, Sendable {
    case none
    case preparing
    case downloading(percent: Float, bytes: Int64)
    case paused
    case waitingForNetwork
    case failed(String)
    case invalid
    case completed
}

/// 一个视频下载任务（一集）。
public struct DownloadRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var url: String
    public var title: String
    public var episode: String
    public var referer: String
    /// preparing / downloading / paused / failed / completed
    public var state: String
    public var error: String?
    public var downloadedBytes: Int64
    public var segmentsDone: Int
    public var segmentsTotal: Int
    public var createdAt: Int64
    public var updatedAt: Int64
    /// 暂停原因：user（手动暂停）/ priority（当前集插队时临时暂停）/ interrupted（App 退出中断）
    public var pauseReason: String? = nil

    public var status: DownloadStatus {
        switch state {
        case "preparing": return .preparing
        case "downloading":
            let percent: Float = segmentsTotal > 0
                ? Float(segmentsDone) / Float(segmentsTotal)
                : 0
            return .downloading(percent: percent, bytes: downloadedBytes)
        case "paused": return .paused
        case "failed": return .failed(error ?? "")
        case "completed": return .completed
        default: return .none
        }
    }
}

/// HLS 视频下载管理：解析 m3u8、顺序下载分片并落盘，支持暂停/继续/删除/当前集插队。
@MainActor
public final class VideoDownloadManager: ObservableObject {
    public static let shared = VideoDownloadManager()

    public nonisolated static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 " +
        "(KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    @Published public private(set) var records: [DownloadRecord] = []

    private let rootDirectory: URL
    private let indexURL: URL
    private let session: URLSession
    private var tasks: [String: Task<Void, Never>] = [:]
    private var priorityOwner: String?
    private var priorityPaused: Set<String> = []
    private var referer: String = ""

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("WebFilm/downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.rootDirectory = base
        self.indexURL = base.appendingPathComponent("index.json")
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 60 * 60
        config.httpMaximumConnectionsPerHost = 4
        self.session = URLSession(configuration: config)
        loadIndex()
    }

    // MARK: - 查询

    public nonisolated static func idFor(_ url: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in url.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    public func record(for url: String) -> DownloadRecord? {
        let id = Self.idFor(url)
        return records.first { $0.id == id }
    }

    public func record(id: String) -> DownloadRecord? {
        records.first { $0.id == id }
    }

    public func status(for url: String) -> DownloadStatus {
        record(for: url)?.status ?? .none
    }

    public func ids() -> Set<String> {
        Set(records.map { $0.id })
    }

    public func setReferer(_ referer: String) {
        self.referer = referer
    }

    /// 返回本地播放地址；下载中也可以边下边播，由 LocalMediaServer 等待对应分片。
    public func localPlaybackURL(for url: String) -> URL? {
        guard let record = record(for: url) else { return nil }
        return LocalMediaServer.shared.playbackURL(downloadId: record.id)
    }

    public func cacheSize() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: rootDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    // MARK: - 操作

    @discardableResult
    public func enqueue(url: String, title: String, episode: String, referer: String? = nil) -> String {
        if let given = referer, !given.isEmpty { self.referer = given }
        let id = Self.idFor(url)
        if let existing = records.first(where: { $0.id == id }) {
            if existing.state == "paused" || existing.state == "failed" {
                resume(id: id)
            }
            return id
        }
        let now = nowMs()
        let record = DownloadRecord(
            id: id,
            url: url,
            title: title,
            episode: episode,
            referer: self.referer,
            state: "preparing",
            error: nil,
            downloadedBytes: 0,
            segmentsDone: 0,
            segmentsTotal: 0,
            createdAt: now,
            updatedAt: now
        )
        records.insert(record, at: 0)
        persist()
        start(id: id)
        return id
    }

    public func focus(id: String) {
        priorityOwner = id
        for record in records where record.id != id &&
            (record.state == "downloading" || record.state == "preparing") {
            priorityPaused.insert(record.id)
            tasks[record.id]?.cancel()
            tasks[record.id] = nil
            update(id: record.id) { rec in
                rec.state = "paused"
                rec.pauseReason = "priority"
                rec.updatedAt = self.nowMs()
            }
        }
        if let target = records.first(where: { $0.id == id }),
           target.state == "paused" || target.state == "failed" {
            priorityPaused.remove(id)
            start(id: id)
        }
    }

    public func pause(id: String) {
        priorityPaused.remove(id)
        guard let record = records.first(where: { $0.id == id }),
              record.state == "downloading" || record.state == "preparing" else { return }
        tasks[id]?.cancel()
        tasks[id] = nil
        update(id: id) { rec in
            rec.state = "paused"
            rec.pauseReason = "user"
            rec.updatedAt = self.nowMs()
        }
        finishPriorityIfNeeded(id)
    }

    public func resume(id: String) {
        priorityPaused.remove(id)
        guard let record = records.first(where: { $0.id == id }),
              record.state == "paused" || record.state == "failed" else { return }
        start(id: id)
    }

    public func remove(id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        priorityPaused.remove(id)
        let dir = rootDirectory.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        records.removeAll { $0.id == id }
        persist()
        finishPriorityIfNeeded(id)
    }

    public func clearAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        priorityPaused.removeAll()
        records.removeAll()
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent != "index.json" {
                try? fm.removeItem(at: item)
            }
        }
        persist()
    }

    // MARK: - 下载实现

    private func start(id: String) {
        guard let record = records.first(where: { $0.id == id }) else { return }
        tasks[id]?.cancel()
        let dir = rootDirectory.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        update(id: id) { rec in
            rec.state = "preparing"
            rec.error = nil
            rec.pauseReason = nil
            rec.updatedAt = self.nowMs()
        }
        let urlString = record.url
        let referer = record.referer.isEmpty ? self.referer : record.referer
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.download(id: id, urlString: urlString, referer: referer)
            } catch is CancellationError {
                // 暂停/删除：状态已由调用方写入
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    self.update(id: id) { rec in
                        rec.state = "failed"
                        rec.error = error.localizedDescription
                        rec.updatedAt = self.nowMs()
                    }
                    self.tasks[id] = nil
                    self.finishPriorityIfNeeded(id)
                }
            }
        }
    }

    private func download(id: String, urlString: String, referer: String) async throws {
        guard let url = URL(string: urlString) else {
            throw NSError(domain: "VideoDownload", code: 1, userInfo: [NSLocalizedDescriptionKey: "无效的视频地址"])
        }
        let dir = rootDirectory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var headers = ["User-Agent": Self.userAgent]
        if !referer.isEmpty { headers["Referer"] = referer }

        // 1. 取首段数据，判断是 HLS 播放列表还是直接媒体文件
        var playlistURL = url
        var firstData = try await fetchData(url: playlistURL, headers: headers)
        var playlistText = Self.decodePlaylist(firstData)
        if playlistText == nil {
            // 直接媒体文件（mp4 等）：整文件落盘后由本地服务按 Range 提供
            let mediaURL = dir.appendingPathComponent("media.dat")
            try firstData.write(to: mediaURL, options: .atomic)
            let manifest = DownloadManifest(
                playlist: "",
                segmentCount: 1,
                keyCount: 0,
                initCount: 0,
                directFile: "media.dat"
            )
            let data = try JSONEncoder().encode(manifest)
            try data.write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)
            await MainActor.run {
                self.update(id: id) { rec in
                    rec.state = "completed"
                    rec.segmentsTotal = 1
                    rec.segmentsDone = 1
                    rec.downloadedBytes = Int64(firstData.count)
                    rec.error = nil
                    rec.updatedAt = self.nowMs()
                }
                self.tasks[id] = nil
                self.finishPriorityIfNeeded(id)
            }
            return
        }

        // 主列表：选带宽最高的变体
        if playlistText!.contains("#EXT-X-STREAM-INF") {
            if let variant = Self.bestVariant(in: playlistText!, baseURL: playlistURL) {
                playlistURL = variant
                firstData = try await fetchData(url: variant, headers: headers)
                playlistText = Self.decodePlaylist(firstData) ?? ""
            }
        }
        try Task.checkCancellation()
        guard let mediaPlaylist = playlistText else {
            throw NSError(domain: "VideoDownload", code: 2, userInfo: [NSLocalizedDescriptionKey: "播放列表解码失败"])
        }

        let parsed = Self.parseMediaPlaylist(mediaPlaylist, baseURL: playlistURL)

        // 2. 先写清单，让本地服务立刻可以开始重写播放列表（边下边播）
        let manifest = DownloadManifest(
            playlist: mediaPlaylist,
            segmentCount: parsed.segments.count,
            keyCount: parsed.keys.count,
            initCount: parsed.maps.count
        )
        let manifestData = try JSONEncoder().encode(manifest)
        try manifestData.write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)
        await MainActor.run {
            self.update(id: id) { rec in
                rec.state = "downloading"
                rec.segmentsTotal = parsed.segments.count
                rec.updatedAt = self.nowMs()
            }
        }

        // 3. 下载密钥（已存在则跳过，便于续传）
        for (index, keyURL) in parsed.keys.enumerated() {
            try Task.checkCancellation()
            let fileURL = dir.appendingPathComponent("key_\(index).key")
            if Self.nonEmptyFile(fileURL) { continue }
            let data = try await fetchData(url: keyURL, headers: headers)
            try data.write(to: fileURL, options: .atomic)
        }
        // 4. 下载 fMP4 初始化段
        for (index, mapURL) in parsed.maps.enumerated() {
            try Task.checkCancellation()
            let fileURL = dir.appendingPathComponent("init_\(index).mp4")
            if Self.nonEmptyFile(fileURL) { continue }
            let data = try await fetchData(url: mapURL, headers: headers)
            try data.write(to: fileURL, options: .atomic)
        }
        // 5. 顺序下载分片（已存在的分片跳过）
        var bytes: Int64 = 0
        var doneCount = 0
        for (index, segURL) in parsed.segments.enumerated() {
            try Task.checkCancellation()
            let fileURL = dir.appendingPathComponent("seg_\(index).ts")
            if Self.nonEmptyFile(fileURL) {
                let existing = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                bytes += Int64(existing)
                doneCount = index + 1
                continue
            }
            let data = try await fetchData(url: segURL, headers: headers)
            try data.write(to: fileURL, options: .atomic)
            bytes += Int64(data.count)
            doneCount = index + 1
            let done = doneCount
            await MainActor.run {
                self.update(id: id) { rec in
                    rec.segmentsDone = done
                    rec.downloadedBytes = bytes
                    rec.updatedAt = self.nowMs()
                }
            }
        }
        try Task.checkCancellation()

        await MainActor.run {
            self.update(id: id) { rec in
                rec.state = "completed"
                rec.segmentsDone = rec.segmentsTotal
                rec.downloadedBytes = bytes
                rec.error = nil
                rec.pauseReason = nil
                rec.updatedAt = self.nowMs()
            }
            self.tasks[id] = nil
            self.finishPriorityIfNeeded(id)
        }
    }

    private nonisolated static func nonEmptyFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else { return false }
        return size > 0
    }

    /// 只有内容像 HLS 播放列表时才按 UTF-8 文本返回，否则返回 nil（直接媒体文件）。
    private nonisolated static func decodePlaylist(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF} \r\n\t"))
        guard trimmed.hasPrefix("#EXTM3U") else { return nil }
        return text
    }

    private func finishPriorityIfNeeded(_ id: String) {
        guard priorityOwner == id else { return }
        priorityOwner = nil
        let pending = priorityPaused
        priorityPaused.removeAll()
        for other in pending {
            if let rec = records.first(where: { $0.id == other }), rec.state == "paused" {
                start(id: other)
            }
        }
    }

    private func update(id: String, _ mutate: (inout DownloadRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        mutate(&records[index])
        let state = records[index].state
        let dir = rootDirectory.appendingPathComponent(id, isDirectory: true)
        if FileManager.default.fileExists(atPath: dir.path) {
            try? Data(state.utf8).write(to: dir.appendingPathComponent("state.txt"), options: .atomic)
        }
        persist()
    }

    private func fetchText(url: URL, headers: [String: String]) async throws -> String {
        let data = try await fetchData(url: url, headers: headers)
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "VideoDownload", code: 2, userInfo: [NSLocalizedDescriptionKey: "播放列表解码失败"])
        }
        return text
    }

    private func fetchData(url: URL, headers: [String: String]) async throws -> Data {
        var request = URLRequest(url: url)
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(
                domain: "VideoDownload",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]
            )
        }
        return data
    }

    // MARK: - 播放列表解析

    private nonisolated static func resolve(_ raw: String, base: URL) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), url.scheme != nil { return url }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }

    nonisolated static func bestVariant(in playlist: String, baseURL: URL) -> URL? {
        let lines = playlist.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var bestBandwidth = -1
        var bestURL: URL?
        var pendingBandwidth = -1
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("#EXT-X-STREAM-INF") {
                if let range = trimmed.range(of: "BANDWIDTH=(\\d+)", options: .regularExpression) {
                    let digits = trimmed[range].replacingOccurrences(of: "BANDWIDTH=", with: "")
                    pendingBandwidth = Int(digits) ?? 0
                } else {
                    pendingBandwidth = 0
                }
            } else if !trimmed.isEmpty && !trimmed.hasPrefix("#") && pendingBandwidth >= 0 {
                if pendingBandwidth > bestBandwidth, let url = resolve(trimmed, base: baseURL) {
                    bestBandwidth = pendingBandwidth
                    bestURL = url
                }
                pendingBandwidth = -1
            }
        }
        return bestURL
    }

    struct ParsedPlaylist {
        var segments: [URL] = []
        var keys: [URL] = []
        var maps: [URL] = []
    }

    nonisolated static func parseMediaPlaylist(_ playlist: String, baseURL: URL) -> ParsedPlaylist {
        var parsed = ParsedPlaylist()
        let lines = playlist.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("#EXT-X-KEY") {
                if trimmed.contains("METHOD=NONE") { continue }
                if let uri = attribute("URI", in: trimmed), let url = resolve(uri, base: baseURL) {
                    parsed.keys.append(url)
                }
            } else if trimmed.hasPrefix("#EXT-X-MAP") {
                if let uri = attribute("URI", in: trimmed), let url = resolve(uri, base: baseURL) {
                    parsed.maps.append(url)
                }
            } else if trimmed.hasPrefix("#") {
                continue
            } else if let url = resolve(trimmed, base: baseURL) {
                parsed.segments.append(url)
            }
        }
        return parsed
    }

    private nonisolated static func attribute(_ name: String, in line: String) -> String? {
        guard let range = line.range(of: "\(name)=\"([^\"]*)\"", options: .regularExpression) else {
            return nil
        }
        let token = String(line[range])
        guard let firstQuote = token.firstIndex(of: "\""),
              let lastQuote = token.lastIndex(of: "\""),
              firstQuote < lastQuote else { return nil }
        return String(token[token.index(after: firstQuote)..<lastQuote])
    }

    // MARK: - 持久化

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([DownloadRecord].self, from: data) else {
            return
        }
        // 进程重启后，未完成的任务转为暂停并标记为中断；下次打开 App 自动恢复（手动暂停的除外）
        records = decoded.map { rec in
            var copy = rec
            if copy.state == "downloading" || copy.state == "preparing" {
                copy.state = "paused"
                copy.pauseReason = "interrupted"
            }
            if copy.state == "completed" {
                let manifestURL = rootDirectory
                    .appendingPathComponent(copy.id, isDirectory: true)
                    .appendingPathComponent("manifest.json")
                if !FileManager.default.fileExists(atPath: manifestURL.path) {
                    copy.state = "failed"
                    copy.error = "缓存已丢失"
                }
            }
            return copy
        }
        for rec in records {
            let dir = rootDirectory.appendingPathComponent(rec.id, isDirectory: true)
            if FileManager.default.fileExists(atPath: dir.path) {
                try? Data(rec.state.utf8).write(to: dir.appendingPathComponent("state.txt"), options: .atomic)
            }
        }
        let resumeIds = records
            .filter { $0.state == "paused" && $0.pauseReason != "user" }
            .map { $0.id }
        if !resumeIds.isEmpty {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for id in resumeIds {
                    if let rec = self.records.first(where: { $0.id == id }), rec.state == "paused" {
                        self.start(id: id)
                    }
                }
            }
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}
