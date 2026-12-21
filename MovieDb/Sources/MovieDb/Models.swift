import Foundation

/// 一个系列（合集）。
public struct Series: Codable, Sendable, Equatable {
    public let tmdbId: Int
    public let name: String
    public let movies: [SeriesMovie]

    public init(tmdbId: Int, name: String, movies: [SeriesMovie]) {
        self.tmdbId = tmdbId
        self.name = name
        self.movies = movies
    }
}

/// 系列里的一部电影。
public struct SeriesMovie: Codable, Sendable, Equatable {
    public let tmdbId: Int
    public let title: String
    public let originalTitle: String
    public let year: String

    public init(tmdbId: Int, title: String, originalTitle: String, year: String) {
        self.tmdbId = tmdbId
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
    }
}
