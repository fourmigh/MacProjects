import Foundation

/// 标题 -> 系列的本地缓存，用 Application Support 下的 JSON 文件保存。
final class SeriesStore {
    private let fileURL: URL
    private let lock = NSLock()
    private var cache: [String: Series] = [:]

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!.appendingPathComponent("MovieDb", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.fileURL = base.appendingPathComponent("series_cache.json")
        loadFromDisk()
    }

    func load(title: String) -> Series? {
        lock.lock()
        defer { lock.unlock() }
        return cache[title]
    }

    func save(title: String, series: Series) {
        lock.lock()
        cache[title] = series
        let snapshot = cache
        lock.unlock()
        persist(snapshot)
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        if let decoded = try? JSONDecoder().decode([String: Series].self, from: data) {
            cache = decoded
        }
    }

    private func persist(_ snapshot: [String: Series]) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
