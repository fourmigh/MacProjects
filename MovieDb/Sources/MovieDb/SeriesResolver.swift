import Foundation

/// 标题 -> 系列：本地缓存优先，未命中查 TMDb 并缓存。
public final class SeriesResolver {
    private let store: SeriesStore
    private let client: TmdbClient

    public init(apiKey: String, cacheDirectory: URL? = nil) {
        self.store = SeriesStore(directory: cacheDirectory)
        self.client = TmdbClient(apiKey: apiKey)
    }

    public func resolve(title: String) async -> Series? {
        let cleaned = SeriesResolver.cleanTitle(title)
        if cleaned.isEmpty { return nil }
        if let cached = store.load(title: cleaned) { return cached }
        do {
            guard let movieId = await client.searchMovie(title: cleaned) else { return nil }
            guard let (collectionId, collectionName) = await client.collectionId(movieId: movieId) else {
                return nil
            }
            let movies = await client.collection(id: collectionId)
            guard movies.count >= 2 else { return nil }
            let series = Series(tmdbId: collectionId, name: collectionName, movies: movies)
            store.save(title: cleaned, series: series)
            return series
        }
    }

    /// 去掉括号、分辨率、画质、解说等噪声，保留主片名。
    public static func cleanTitle(_ title: String) -> String {
        var value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.replacingOccurrences(of: "\\s*（[^）]*）", with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: "\\s*\\([^)]*\\)", with: "", options: .regularExpression)
        value = value.replacingOccurrences(
            of: "(?i)(高清|超清|蓝光|HD中字|HD|中字|无删减|未删减|完整版|4K|1080[Pp]|720[Pp]).*$",
            with: "",
            options: .regularExpression
        )
        value = value.replacingOccurrences(of: "(?i)(解说|预告|花絮).*$", with: "", options: .regularExpression)
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
