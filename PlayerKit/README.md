# PlayerKit（macOS 共享库）

Android 版 [`PlayerKit`](../../AndroidProjects/PlayerKit) 播放器模块的原生 macOS 移植，做成同级独立 Swift Package：
观看历史、播放器设置、AVPlayer 播放窗口、HLS 下载与本地媒体服务。库本身不依赖具体站点，
通过 `PlayerEvents` 把进度/切集/修复请求回传给宿主。

## 使用

```swift
// Package.swift
.package(path: "../PlayerKit")
// target dependencies
.product(name: "PlayerKit", package: "PlayerKit")
```

PlayerKit 依赖同级的 [`../LayoutKit`](../LayoutKit/README.md) 与 [`../GestureKit`](../GestureKit/README.md)：
LayoutKit 负责界面缩放，GestureKit 提供通用触控板手势识别和窗口全屏切换，PlayerKit 在此基础上实现播放器的亮度/音量/进度/双击/全屏映射。

要求 macOS 13+，`swift-tools-version:5.9`。

## 对外接口

- **模型**：`PlayerEpisode`、`HistoryEntry`、`EpisodeProgress`、
  `EpisodeSource`、`EpisodeSeed`、`SeriesMemberSeed`、`PlayerRepairRequest`、`formatDuration(_:)`
- **历史**：`HistoryStore`（`load` / `record` / `updateProgress` / `seedEpisodes` / `setLastPlayer` /
  `setVideoUrl` / `fillVideoUrl` / `updatePage` / `setCurrentEpisode` / `remove` / `removeEpisode` /
  `setSeries` / `upsertSeriesEntry` / `replaceEpisodeSource` / `setEpisodeInvalid` / `clear`）。
  JSON 写入 `~/Library/Application Support/WebFilm/history.json`，结构与 Android `HistoryStore` 兼容，最多 100 条。
- **隐藏历史**：`HistoryStore.visibleEntries()` 只返回未隐藏条目；`hide(key:)` / `hideAll()` / `unhide(key:)`
  将隐藏状态单独存入 `history-hidden.json`，不删除观看进度、不参与同步；详情页仍可读取完整历史显示每集进度。
- **设置**：`PlayerPreferences.shared`（`autoDownloadOnWifi`、`downloadOnMobileData`、
  `accentColor`、`titleAlpha`、`volume`、`brightness`、`gestureBrightnessEnabled`、`gestureVolumeEnabled`），
  保存在 UserDefaults；`Color(argb:)` 扩展。播放器音量和画面亮度（仅播放器内遮罩）会被记住。
- **事件总线**：
  - `PlayerEvents.listener: PlayerProgressListener?`：播放进度、切集、当前播放器、视频地址回传；
  - `PlayerEvents.repairHandler`：源失效/下载失败时宿主重新搜索并替换源；
  - `PlayerEvents.prepareEpisode`：播放器切集前通知宿主为新的一集创建下载并插队；
  - `PlayerEvents.overlayAlpha`：浮层透明度。
- **播放器**：`PlayerLauncher.launch(...)`、`PlayerLauncher.close()`、
  `PlayerSession`、`PlayerHost.shared`、`PlayerView`。`PlayerLauncher.launch` 只把会话放到 `PlayerHost.shared.session`，
  由宿主在主窗口内嵌 `PlayerView`，**不再创建独立 NSWindow**。`PlayerSession` 基于 `AVPlayer`/`AVPlayerView`，
  支持选集、倍速、自动连播、续播、下载等待/失败重试；只通过 `LocalMediaServer` 播本地缓存，不回退远端直链。
  `PlayerView` 基于 GestureKit 的 `TrackpadGestureMonitor` / `TrackpadTouchView` / `WindowGestureEngine`：
  触控板左半边上下滑调画面遮罩亮度，右半边上下滑调播放器音量，左右滑快进/快退（拿不到触摸点时回退到鼠标指针位置），
  不修改系统亮度/音量；触控板双击/鼠标双击任意位置暂停或播放（带去重）；双指张开/捏合切换全屏（窗口标准全屏）；
  三指下滑走 GestureKit 默认动作最小化窗口，三指上滑默认关闭窗口但可由宿主通过
  `PlayerHost.shared.gestureActionOverride` 覆盖（WebFilm 覆盖为关闭播放器）。
  播放器失焦/最小化时自动暂停，回到前台只恢复这次自动暂停的播放；手动暂停不自动继续，画中画时不自动暂停。
  全屏和画中画由顶栏自定义按钮接管（全屏走窗口标准全屏，画中画用独立 AVPlayerLayer 驱动
  AVPictureInPictureController），并关闭 AVPlayerView 左上角全部原生悬浮按钮。
- **下载**：`VideoDownloadManager.shared`（`ObservableObject`）：`enqueue` / `focus` / `pause` / `resume` /
  `remove` / `clearAll`、`record(for:)`、`status(for:)`、`ids()`、`localPlaybackURL(for:)`、`cacheSize()`。
  下载任务与分片在 `~/Library/Application Support/WebFilm/downloads/`，`index.json` 持久化队列。
- **本地媒体服务**：`LocalMediaServer.shared` 用 `NWListener` 监听 `127.0.0.1` 随机端口，并发处理连接，
  支持 GET/HEAD/Range；重写 m3u8 里的分片/密钥/初始化段地址为本地 HTTP 地址；未下完的分片/密钥/初始化段会等待
  下载线程写好后返回，实现边下边播；直接媒体文件也可按 Range 本地播放。
- **历史面板**：`HistoryPanel` SwiftUI 视图，宿主传入数据与动作回调（打开、下载/暂停/继续/删除、清空、复制链接）。
- **最后画面**：`PlayerLastFrameStore.shared` 在退出播放器时保存当前帧截图与 `LastPlaybackSnapshot`
  （历史 key、集 key、标题、集名、进度、平均亮度）到 `~/Library/Application Support/WebFilm/last-frame.jpg/.json`，
  宿主可用于搜索页背景、按亮度调整遮罩并实现点击续播。
- **播放器设置界面**（`PlayerSettingsViews.swift`，可直接嵌入宿主设置页）：
  - `PlayerDefaultSettingView()`：内置播放器说明、Wi-Fi 自动下载开关
  - `PlayerGestureSettingView()`：亮度、音量、快进/快退、双击、双指全屏、三指最小化/关闭手势开关
  - `PlayerAccentSettingView()`：主题强调色选择
  - `PlayerSettingsCard`：可复用的设置卡片容器
- **文案**：`PlayerStrings` 提供默认中文文案，宿主可设置 `PlayerStrings.lookup` 接入自己的本地化表。
  设置界面使用以下 key（宿主可按需在自己的 `Localizable.strings` 中翻译，缺翻译回退中文）：
  `settings.player.title/desc`、`settings.autoDownload.title/desc`、
  `settings.accent.title/desc`、`accent.blue/purple/green/orange/pink/red/teal`、
  `settings.gesture.title/desc/brightness/volume/seek/doubleTap/pinch/minimize/close`、`player.volume/brightness`、`player.resumeDownload`、
  `player.localServerError`、`gesture.volume`、`gesture.brightness`、`gesture.seekForward/seekBackward`、
  `gesture.play`、`gesture.pause`，以及 `history.*` / `player.*` 等。

## 历史同步辅助（业务合并规则）

- `HistoryStore.snapshot()` / `mergeRemote(_:)`：快照（条目 + `deleted` 墓碑 + `clearedAt`）与合并写回，规则与 Android 版 `HistoryMerge` 完全一致（集取并集、只认真正看过的进度、当前集跟随较新一端、系列合集吸收 `p:{videoId}`、墓碑与清空、前 100 条）。
- `encodeSnapshot(_:)` / `decodeSnapshot(from:)`：同步快照 JSON 编解码；`history.json` 数组字段保持不变，墓碑和清空时间单独存同目录的 `history-sync.json`。
- 删除整部剧、删除一集、清空、换源替换旧集 key 都会写时间戳墓碑；`seedEpisodes` 对没看过的预填集 `updatedAt = 0`。
- 合并逻辑不涉及网络，`LanLink` 模块只负责搬运快照字节。
- 自测：`swift run PlayerKitSelfTest`（合并、墓碑、系列吸收、交换律/幂等、存储合并读写往返）。

## 与 Android 版的差异

- 不打包资源 bundle；文案通过 `PlayerStrings.lookup` 由宿主注入。
- 不使用 Media3，内置播放器是系统 `AVPlayer` + `AVPlayerView`。
- 下载器是自研 HLS 下载（播放列表、密钥、初始化段、分片顺序下载，支持断点续传跳过已存在分片）和直接媒体文件下载，
  不依赖 Android `DownloadManager` 与前台服务。
- 播放逻辑与 Android 一致：只读本地缓存、边下边播；嵌入式播放由 `PlayerHost` + `PlayerView` 实现。
