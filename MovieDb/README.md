# MovieDb（macOS 共享库）

Android 版 [`MovieDb`](../../AndroidProjects/MovieDb) 的原生 macOS 移植，做成同级独立 Swift Package：
用 TMDb 查询电影所属系列（合集）及系列内全部电影，并带本地缓存与标题清洗。

## 使用

```swift
// Package.swift
.package(path: "../MovieDb")
// target dependencies
.product(name: "MovieDb", package: "MovieDb")
```

要求 macOS 12+，`swift-tools-version:5.9`。

## 对外接口

- `Series`：`tmdbId`、`name`、`movies: [SeriesMovie]`
- `SeriesMovie`：`tmdbId`、`title`、`originalTitle`、`year`
- `SeriesResolver(apiKey: String, cacheDirectory: URL? = nil)`
  - `resolve(title: String) async -> Series?`：搜索电影 → 查 `belongs_to_collection` → 取合集电影；
    合集少于 2 部视为非系列返回 `nil`；结果缓存到 `series_cache.json`
  - `static cleanTitle(_:)`：去掉括号注记、画质、解说/预告/花絮等噪声
- 请求 `https://api.tmdb.org`，使用 v3 `api_key` 查询参数，超时 8 秒（资源 12 秒）。

## 缓存与 API Key

- 默认缓存目录 `~/Library/Application Support/MovieDb/series_cache.json`；
  WebFilm 传入 `~/Library/Application Support/WebFilm/`，把系列缓存放在 WebFilm 目录下。
- API Key 由调用方传入，不写进代码；WebFilm 从 Keychain 读取设置里保存的 Key。
