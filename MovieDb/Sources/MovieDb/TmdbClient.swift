import Foundation

/// TMDb API 客户端，使用国内可直连的短域名 api.tmdb.org。
final class TmdbClient {
    private let apiKey: String
    private let baseUrl: String
    private let session: URLSession

    init(apiKey: String, baseUrl: String = "https://api.tmdb.org") {
        self.apiKey = apiKey
        self.baseUrl = baseUrl
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpAdditionalHeaders = ["User-Agent": "MovieDb/1.0"]
        self.session = URLSession(configuration: config)
    }

    func searchMovie(title: String) async -> Int? {
        let json = await get("/3/search/movie", query: [
            "query": title,
            "language": "zh-CN",
        ])
        guard let results = json["results"] as? [[String: Any]], let first = results.first else {
            return nil
        }
        let id = (first["id"] as? NSNumber)?.intValue ?? 0
        return id > 0 ? id : nil
    }

    /// 返回 (合集 id, 合集名)，电影不属于任何系列时返回 nil。
    func collectionId(movieId: Int) async -> (Int, String)? {
        let json = await get("/3/movie/\(movieId)", query: ["language": "zh-CN"])
        guard let col = json["belongs_to_collection"] as? [String: Any] else { return nil }
        let id = (col["id"] as? NSNumber)?.intValue ?? 0
        let name = col["name"] as? String ?? ""
        return id > 0 ? (id, name) : nil
    }

    func collection(id: Int) async -> [SeriesMovie] {
        let json = await get("/3/collection/\(id)", query: ["language": "zh-CN"])
        guard let parts = json["parts"] as? [[String: Any]] else { return [] }
        return parts.map { item in
            SeriesMovie(
                tmdbId: (item["id"] as? NSNumber)?.intValue ?? 0,
                title: item["title"] as? String ?? "",
                originalTitle: item["original_title"] as? String ?? "",
                year: String((item["release_date"] as? String ?? "").prefix(4))
            )
        }
    }

    private func get(_ path: String, query: [String: String]) async -> [String: Any] {
        var components = URLComponents(string: "\(baseUrl)\(path)")
        var items = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        items.append(URLQueryItem(name: "api_key", value: apiKey))
        components?.queryItems = items
        guard let url = components?.url else { return [:] }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return [:]
            }
            let obj = try JSONSerialization.jsonObject(with: data)
            return obj as? [String: Any] ?? [:]
        } catch {
            return [:]
        }
    }
}
