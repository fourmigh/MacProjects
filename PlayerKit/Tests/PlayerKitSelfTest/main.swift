import Foundation
import PlayerKit

var failures = 0
var checks = 0

func checkFailed(_ message: String, file: StaticString = #file, line: UInt = #line) {
    failures += 1
    print("FAIL \(file):\(line) \(message)")
}

func XCTAssertEqual<T: Equatable>(_ a: T, _ b: T, _ message: String = "", file: StaticString = #file, line: UInt = #line) {
    checks += 1
    if a != b { checkFailed("XCTAssertEqual: \(a) != \(b) \(message)", file: file, line: line) }
}

func XCTAssertTrue(_ value: Bool, _ message: String = "", file: StaticString = #file, line: UInt = #line) {
    checks += 1
    if !value { checkFailed("XCTAssertTrue \(message)", file: file, line: line) }
}

func XCTAssertFalse(_ value: Bool, _ message: String = "", file: StaticString = #file, line: UInt = #line) {
    checks += 1
    if value { checkFailed("XCTAssertFalse \(message)", file: file, line: line) }
}

func XCTAssertNil<T>(_ value: T?, _ message: String = "", file: StaticString = #file, line: UInt = #line) {
    checks += 1
    if value != nil { checkFailed("XCTAssertNil: \(String(describing: value)) \(message)", file: file, line: line) }
}

func XCTAssertNotNil<T>(_ value: T?, _ message: String = "", file: StaticString = #file, line: UInt = #line) {
    checks += 1
    if value == nil { checkFailed("XCTAssertNotNil \(message)", file: file, line: line) }
}

final class HistoryMergeTests {

    private func ep(
        _ p: Int64 = 0, _ d: Int64 = 0, _ t: Int64 = 0,
        name: String = "", url: String = "", video: String = "",
        player: String = "web", sources: [EpisodeSource] = [],
        order: Int = 0, bad: Bool = false, q: Int = 0
    ) -> EpisodeProgress {
        EpisodeProgress(
            positionMs: p, durationMs: d, updatedAt: t,
            episodeName: name, url: url, videoUrl: video, lastPlayer: player,
            sources: sources, order: order, sourceInvalid: bad, qualityRank: q
        )
    }

    private func entry(
        _ key: String, at: Int64, epKey: String = "",
        eps: [String: EpisodeProgress] = [:], title: String = "剧",
        url: String? = nil, lastPlayer: String = "web", videoUrl: String = "",
        seriesId: Int = 0, seriesName: String = ""
    ) -> HistoryEntry {
        let current = eps[epKey]
        return HistoryEntry(
            key: key, title: title,
            url: url ?? "https://www.1cbh.cc/p/1/0/\(epKey)",
            updatedAt: at,
            episodeName: current?.episodeName ?? "",
            positionMs: current?.positionMs ?? 0,
            durationMs: current?.durationMs ?? 0,
            episodeKey: epKey,
            episodes: eps,
            videoUrl: videoUrl.isEmpty ? (current?.videoUrl ?? "") : videoUrl,
            lastPlayer: lastPlayer,
            seriesId: seriesId,
            seriesName: seriesName
        )
    }

    func testDisjointEntriesAreUnionedAndSorted() {
        let a = HistorySnapshot(entries: [self.entry("p:1", at: 100)])
        let b = HistorySnapshot(entries: [self.entry("p:2", at: 200)])
        let merged = HistoryMerge.merge(a: a, b: b)
        XCTAssertEqual(merged.entries.map { $0.key }, ["p:2", "p:1"])
        XCTAssertEqual(merged, HistoryMerge.merge(a: b, b: a))
    }

    func testPrefilledEpisodesDoNotOverrideWatchedProgress() {
        let watched = self.entry(
            "p:1", at: 50, epKey: "10",
            eps: ["10": self.ep(1000, 2000, 50, name: "第10集", video: "https://cdn/10.m3u8", player: "media3")],
            lastPlayer: "media3"
        )
        let seeded = self.entry(
            "p:1", at: 100, epKey: "",
            eps: [
                "10": self.ep(name: "第10集", url: "url10"),
                "11": self.ep(name: "第11集", url: "url11"),
            ]
        )
        let merged = HistoryMerge.merge(
            a: HistorySnapshot(entries: [watched]),
            b: HistorySnapshot(entries: [seeded])
        )
        let item = merged.entries[0]
        XCTAssertEqual(item.episodeKey, "10")
        XCTAssertEqual(item.positionMs, 1000)
        XCTAssertEqual(item.durationMs, 2000)
        XCTAssertEqual(item.episodes["10"]?.updatedAt, 50)
        XCTAssertEqual(item.episodes["10"]?.positionMs, 1000)
        XCTAssertEqual(item.episodes["11"]?.updatedAt, 0)
        XCTAssertEqual(item.lastPlayer, "media3")
        XCTAssertEqual(Set(item.episodes.keys), ["10", "11"])
        XCTAssertEqual(
            merged,
            HistoryMerge.merge(
                a: HistorySnapshot(entries: [seeded]),
                b: HistorySnapshot(entries: [watched])
            )
        )
    }

    func testCurrentEpisodeFollowsNewerActivity() {
        let a = self.entry(
            "p:1", at: 200, epKey: "5",
            eps: ["5": self.ep(5000, 6000, 200, name: "第5集")],
            lastPlayer: "media3"
        )
        let b = self.entry(
            "p:1", at: 300, epKey: "6",
            eps: [
                "5": self.ep(5000, 6000, 200, name: "第5集"),
                "6": self.ep(900, 6000, 300, name: "第6集"),
            ]
        )
        let merged = HistoryMerge.merge(
            a: HistorySnapshot(entries: [a]),
            b: HistorySnapshot(entries: [b])
        ).entries[0]
        XCTAssertEqual(merged.episodeKey, "6")
        XCTAssertEqual(merged.positionMs, 900)
        XCTAssertEqual(merged.episodes["5"]?.positionMs, 5000)
        XCTAssertEqual(merged.lastPlayer, "web")
    }

    func testSourcesUnionBySidWithNewerWinning() {
        let a = self.entry(
            "p:1", at: 100, epKey: "1",
            eps: ["1": self.ep(10, 100, 100, sources: [
                EpisodeSource(sid: "40", videoUrl: "https://new/1.m3u8"),
                EpisodeSource(sid: "41", videoUrl: "https://a/41.m3u8"),
            ])]
        )
        let b = self.entry(
            "p:1", at: 90, epKey: "1",
            eps: ["1": self.ep(5, 100, 90, sources: [
                EpisodeSource(sid: "40", videoUrl: "https://old/1.m3u8"),
                EpisodeSource(sid: "42", videoUrl: "https://b/42.m3u8"),
            ])]
        )
        let merged = HistoryMerge.merge(
            a: HistorySnapshot(entries: [a]),
            b: HistorySnapshot(entries: [b])
        ).entries[0].episodes["1"]!
        XCTAssertEqual(merged.positionMs, 10)
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: merged.sources.map { ($0.sid, $0.videoUrl) }),
            ["40": "https://new/1.m3u8", "41": "https://a/41.m3u8", "42": "https://b/42.m3u8"]
        )
    }

    func testSeriesAbsorbsLegacyMovieEntry() {
        let series = self.entry(
            "series:100", at: 500, epKey: "v1",
            eps: [
                "v1": self.ep(name: "电影1", order: 0),
                "v2": self.ep(name: "电影2", order: 1),
            ],
            title: "合集", seriesId: 100, seriesName: "合集"
        )
        let legacy = self.entry(
            "p:v1", at: 900, epKey: "0",
            eps: ["0": self.ep(3000, 7000, 900, name: "HD中字", video: "https://cdn/v1.m3u8")],
            title: "电影1", lastPlayer: "media3"
        )
        let other = self.entry("p:999", at: 800, epKey: "1")
        let merged = HistoryMerge.merge(
            a: HistorySnapshot(entries: [series, other]),
            b: HistorySnapshot(entries: [legacy])
        )
        XCTAssertEqual(Set(merged.entries.map { $0.key }), ["series:100", "p:999"])
        let item = merged.entries.first { $0.key == "series:100" }!
        let v1 = item.episodes["v1"]!
        XCTAssertEqual(v1.positionMs, 3000)
        XCTAssertEqual(v1.videoUrl, "https://cdn/v1.m3u8")
        XCTAssertEqual(v1.episodeName, "电影1")
        XCTAssertEqual(item.updatedAt, 900)
        XCTAssertNil(merged.entries.first { $0.key == "p:v1" })
    }

    func testDeleteEntryTombstoneDropsOldButAllowsRewatch() {
        let tomb = ["p:1": Int64(1000)]
        let old = self.entry(
            "p:1", at: 500, epKey: "1",
            eps: ["1": self.ep(10, 100, 500)]
        )
        let dropped = HistoryMerge.merge(
            a: HistorySnapshot(entries: [], deleted: tomb),
            b: HistorySnapshot(entries: [old])
        )
        XCTAssertTrue(dropped.entries.isEmpty)

        let rewatched = self.entry(
            "p:1", at: 1500, epKey: "2",
            eps: [
                "1": self.ep(10, 100, 500),
                "2": self.ep(20, 100, 1500),
            ]
        )
        let restored = HistoryMerge.merge(
            a: HistorySnapshot(entries: [], deleted: tomb),
            b: HistorySnapshot(entries: [rewatched])
        )
        XCTAssertEqual(restored.entries.map { $0.key }, ["p:1"])
        XCTAssertEqual(restored.entries[0].episodeKey, "2")
    }

    func testDeleteEpisodeTombstoneOnlyDropsThatEpisode() {
        let a = HistorySnapshot(
            entries: [
                self.entry("p:1", at: 3000, epKey: "1", eps: ["1": self.ep(9, 100, 3000)]),
            ],
            deleted: [HistoryMerge.tombstoneKey(entryKey: "p:1", episodeKey: "2"): 1000]
        )
        let b = HistorySnapshot(
            entries: [
                self.entry("p:1", at: 1000, epKey: "2", eps: [
                    "1": self.ep(5, 100, 400),
                    "2": self.ep(7, 100, 500),
                ]),
            ]
        )
        let merged = HistoryMerge.merge(a: a, b: b)
        let item = merged.entries[0]
        XCTAssertEqual(Set(item.episodes.keys), ["1"])
        XCTAssertEqual(item.episodeKey, "1")
        XCTAssertEqual(item.positionMs, 9)
    }

    func testClearDropsOldEntriesButKeepsLaterRewatch() {
        let cleared = HistorySnapshot(clearedAt: 1000)
        let other = HistorySnapshot(entries: [
            self.entry("p:1", at: 500, epKey: "1", eps: ["1": self.ep(1, 2, 500)]),
            self.entry("p:2", at: 1500, epKey: "1", eps: ["1": self.ep(3, 4, 1500)]),
        ])
        let merged = HistoryMerge.merge(a: cleared, b: other)
        XCTAssertEqual(merged.entries.map { $0.key }, ["p:2"])
        XCTAssertEqual(merged.clearedAt, 1000)
    }

    func testCapsAtHundredNewest() {
        let many: [HistoryEntry] = (1...120).map { i in
            self.entry("p:\(i)", at: Int64(i) * 10)
        }
        let a = HistorySnapshot(entries: many)
        let merged = HistoryMerge.merge(a: a, b: HistorySnapshot())
        XCTAssertEqual(merged.entries.count, 100)
        XCTAssertEqual(merged.entries.first?.key, "p:120")
        XCTAssertEqual(merged.entries.last?.key, "p:21")
    }

    func testMergeIsCommutativeIdempotentAndStoreRoundTrips() {
        let a = HistorySnapshot(
            entries: [
                self.entry(
                    "p:1", at: 300, epKey: "2",
                    eps: [
                        "1": self.ep(10, 100, 100, name: "第1集", sources: [EpisodeSource(sid: "40", videoUrl: "https://a/1.m3u8")]),
                        "2": self.ep(20, 100, 300, name: "第2集", video: "https://a/2.m3u8"),
                    ],
                    lastPlayer: "media3", videoUrl: "https://a/2.m3u8"
                ),
                self.entry("p:3", at: 200, epKey: "1", eps: ["1": self.ep(5, 10, 200)]),
            ],
            deleted: [HistoryMerge.tombstoneKey(entryKey: "p:9", episodeKey: "1"): 123],
            clearedAt: 50
        )
        let b = HistorySnapshot(
            entries: [
                self.entry(
                    "p:1", at: 250, epKey: "1",
                    eps: [
                        "1": self.ep(15, 100, 250, name: "第1集", sources: [EpisodeSource(sid: "41", videoUrl: "https://b/1.m3u8")]),
                        "3": self.ep(name: "第3集"),
                    ]
                ),
                self.entry("p:4", at: 400, epKey: "0", eps: ["0": self.ep(1, 2, 400)]),
            ],
            deleted: ["p:8": 77],
            clearedAt: 20
        )
        let ab = HistoryMerge.merge(a: a, b: b)
        XCTAssertEqual(ab, HistoryMerge.merge(a: b, b: a))
        XCTAssertEqual(ab, HistoryMerge.merge(a: ab, b: a))
        XCTAssertEqual(ab, HistoryMerge.merge(a: ab, b: b))
        XCTAssertEqual(ab, HistoryMerge.merge(a: ab, b: ab))

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("webfilm-history-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(directory: dir)
        let data = store.encodeSnapshot(ab)
        guard let decoded = store.decodeSnapshot(from: data) else {
            checkFailed("decodeSnapshot returned nil")
            return
        }
        XCTAssertEqual(decoded.clearedAt, ab.clearedAt)
        XCTAssertEqual(decoded.deleted, ab.deleted)
        XCTAssertEqual(decoded.entries.map { $0.key }, ab.entries.map { $0.key })
        XCTAssertEqual(decoded.entries.first, ab.entries.first)

        // 合并进本地存储后再次读取一致
        let merged = store.mergeRemote(decoded)
        XCTAssertEqual(merged.entries, ab.entries)
        XCTAssertEqual(store.load().map { $0.key }, ab.entries.map { $0.key })
        let again = store.snapshot()
        XCTAssertEqual(again, ab)

        // 删除写墓碑并持久化
        store.remove(key: "p:1")
        let afterRemove = store.snapshot()
        XCTAssertNotNil(afterRemove.deleted["p:1"])
        XCTAssertFalse(afterRemove.entries.contains { $0.key == "p:1" })
        XCTAssertEqual(HistoryStore(directory: dir).snapshot(), afterRemove)
    }
}


let suite = HistoryMergeTests()
suite.testDisjointEntriesAreUnionedAndSorted()
suite.testPrefilledEpisodesDoNotOverrideWatchedProgress()
suite.testCurrentEpisodeFollowsNewerActivity()
suite.testSourcesUnionBySidWithNewerWinning()
suite.testSeriesAbsorbsLegacyMovieEntry()
suite.testDeleteEntryTombstoneDropsOldButAllowsRewatch()
suite.testDeleteEpisodeTombstoneOnlyDropsThatEpisode()
suite.testClearDropsOldEntriesButKeepsLaterRewatch()
suite.testCapsAtHundredNewest()
suite.testMergeIsCommutativeIdempotentAndStoreRoundTrips()
if failures == 0 {
    print("OK: \(checks) checks passed")
    exit(0)
} else {
    print("FAILED: \(failures) of \(checks) checks")
    exit(1)
}
