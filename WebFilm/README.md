# WebFilm（macOS）

Android 版 [`WebFilm`](../../AndroidProjects/WebFilm) 的原生 macOS 移植：SwiftUI + `AVPlayer`，
后台通过 HTTP 读取并解析 **茶杯狐（1cbh.cc）** 的影片数据，界面全部使用原生 SwiftUI 控件，不加载网页。

> 仅建议自用。App 只读取站点公开数据并做本地缓存/下载，视频内容由站点提供，版权归其合法持有人所有。

## 功能

- **底部栏目动态读取**：从原站导航解析栏目，按栏目名自动匹配 SF Symbols 图标；缓存在 UserDefaults
- **可配置底部栏**：在「我的 → 栏目」勾选要显示的栏目（最多 8 个）、用上下箭头调整顺序、调整浮层透明度
  （同时作用于底部导航栏和播放器标题栏）；默认不勾选，一个栏目都没选时主界面显示搜索页
- **原生浏览**：栏目页、搜索结果页、详情页全部用 SwiftUI 原生网格/卡片/列表展示，不再加载网页；
  后台 `SiteClient` 通过 URLSession 获取 HTML 并解析栏目、影片卡片、详情与线路，原生布局与站点页面样式解耦
- **搜索**：没有勾选栏目时显示常驻搜索首页；顶栏搜索按钮随时弹出搜索框，提交后显示原生搜索结果网格。
  退出播放器时会截取当前画面作为搜索页背景（自动模糊、按亮度加遮罩、搜索卡片毛玻璃），
  点击空白处直接从上次进度继续播放（历史被删除则自动清除背景）
- **观看历史**：每部剧一条记录，展开后按集号显示；当前集有时钟标记；记录上次使用的播放器与 m3u8；
  第一次播放时自动预填当前线路的所有集；进度条同时显示观看进度（实色）和下载进度（浅色）。
  删除历史会删除对应本地视频文件并隐藏记录，但保留观看进度；再次播放会重新显示。
  详情页每集按钮显示观看进度条、进度时间和“上次看到”标记，视频删除后仍可查看进度并继续播放
- **局域网历史同步（合集）**：同一 Wi-Fi 下作为同步中心与 Android 版 WebFilm 合并观看历史——同一部剧/系列只留一条，
  集数和进度取并集、每集取最新进度、当前集跟随最近观看的一端；首次配对时手机自动发现这台 Mac，
  两端显示同一组 6 位数字（SAS），比对一致后任一端点「允许」即可；之后手机端回前台、切后台和播放中每 60 秒（仅 Wi-Fi）静默同步，
  删除/清空/换源两端保持一致；Mac 设置里可移除已配对设备
- **无线触摸板接收端**：同一 Wi-Fi 下，Android 版 WebFilm 的「我的 → 设置 → 无线触摸板」可把手机当触摸板，
  通过已配对的 LanLink 加密会话控制这台 Mac：单指调亮度/音量、快进快退、双击暂停/播放，双指全屏/关闭播放器/最小化窗口；
  鼠标模式可移动系统光标、左右键单击和滚动。Mac 端由独立 `TouchpadKit` 解码并执行，
  WebFilm 只注册 `touchpad/control` 路由和提供 `touchpad/config` 配置协商；鼠标注入需要给 WebFilm 开启「辅助功能」权限
- **系列电影自动整合**：电影（默认选集 `0`）在后台用 TMDb 查出系列，再搜索站点上的每部电影并预填 m3u8，
  整个系列合并成一条历史；源失效或下载失败时自动重新搜索、验证并替换源播放（需配置 TMDb API Key）
- **内置播放器（AVPlayer）**：在主窗口内全屏覆盖播放（不再新开窗口），系统原生控制栏、选集菜单、0.75x–2x 倍速、
  自动连播下一集；`Esc` 或关闭按钮返回原生详情页/搜索结果页；播放进度回写观看历史，重新进入自动续播（距结尾 30 秒内从头播放）
- **音量/亮度记忆与手势**：播放器音量和画面亮度（仅播放器内遮罩，不改系统亮度）会被记住，下次打开自动恢复；
  顶部栏有音量和亮度滑条；触控板双指上下滑：触控板左半边调亮度、右半边调音量（拿不到触摸位置时回退到鼠标指针位置），
  双指左右滑快进/快退；双指张开/捏合切换全屏；三指下滑最小化窗口（播放器失焦/最小化自动暂停，恢复前台自动继续），
  播放器内三指上滑关闭播放器；触控板双击任意位置暂停/播放；并显示 HUD 提示；
  可在「我的 → 设置 → 播放器手势」分别开关（其他页面不响应三指窗口手势）
- **视频下载与本地播放**：自研 HLS 下载器（解析 m3u8、密钥、fMP4 初始化段与分片）和直接媒体文件下载，
  支持当前集插队、暂停/继续/删除、下载进度展示；打开某集自动创建任务并设为最高优先级，
  **只通过本机 `127.0.0.1` HTTP 服务播放**：清单提前写入，分片未下完时由本地服务等待后返回，实现「先下载、边下边播」；
  下载未就绪显示准备中/下载中，失败可重试；直接媒体文件按 Range 本地播放
- **Wi-Fi 自动下载**：检测到 Wi-Fi 时自动下载历史里每部剧的当前集和下一集（系列按上映顺序）
- **主题颜色 / 缓存管理**：预设强调色同步到 App 主色与播放控件；显示并二次确认清除视频缓存
- **可改域名 / TMDb Key**：在「我的 → 设置」修改站点域名和 TMDb API Key，无需重新打包

## 工程结构

```
WebFilm/
├── Package.swift              # 依赖同级 ../PlayerKit、../MovieDb、../KeychainKit、../LayoutKit 与 ../LanLink
├── app.json                   # AppInstaller 打包声明
├── Sources/WebFilm/           # BrowserController、SiteClient、NativeSiteViews、ContentView、MineView、HistorySyncService 等
├── Resources/
│   ├── zh-Hans.lproj/Localizable.strings
│   └── en.lproj/Localizable.strings
├── Support/Info.plist         # 链接进可执行文件的 __TEXT,__info_plist（ATS 等）
└── scripts/setup.sh, run.sh   # 构建脚本与本地调试启动脚本（AppInstaller 直接启动 .build/release/WebFilm）
```

共享库在仓库根目录同级目录：

- [`../PlayerKit`](../PlayerKit/README.md)：历史、设置、播放器、下载与本地媒体服务；
- [`../MovieDb`](../MovieDb/README.md)：TMDb 系列解析与缓存；
- [`../KeychainKit`](../KeychainKit/README.md)：TMDb Key 等敏感数据的 Keychain 读写与迁移；
- [`../LayoutKit`](../LayoutKit/README.md)：界面控件按窗口大小与黄金比例缩放，播放器控件放大比例约为普通界面的一半；
- [`../GestureKit`](../GestureKit/README.md)：通用触控板手势识别与窗口全屏切换，PlayerKit 手势功能的底层实现；
- [`../LanLink`](../LanLink/README.md)：局域网加密通道（Bonjour 广播、数字比对配对、长期公钥固定、AES-GCM 路由收发），与 Android 版线协议一致。
  WebFilm 在 `Sync/HistorySyncService.swift` 里注册 `history/sync` 路由，业务负载是 PlayerKit 的历史快照。
- [`../TouchpadKit`](../TouchpadKit/README.md)：无线触摸板接收端，解码 `touchpad/control` 动作帧并执行播放器/窗口/鼠标操作；
  与历史同步共用同一个 LanLink 服务和已配对设备，由 `HistorySyncService.attach` 一行挂接。

## 构建与运行

```bash
# 仓库根目录
./AppInstaller.app/Contents/MacOS/AppInstaller --build WebFilm
open apps/WebFilm.app
```

也可以直接：

```bash
cd WebFilm
./scripts/setup.sh          # swift build -c release，并内嵌 Support/Info.plist
./scripts/run.sh            # 本地调试：源码比二进制新时自动重建后启动
```

`app.json` 里设置了 `entry: [".build/release/WebFilm"]`、`bundleExecutable: true`、`resources: ["Resources"]`
和 `alwaysRunSetup: true`，这样 AppInstaller 每次构建都会重跑 `scripts/setup.sh`，把编译出的可执行文件复制进
`.app/Contents/MacOS/WebFilm` 并签名，打包后的 App 自带 `.lproj` 资源，运行时不依赖项目目录。

要求 macOS 13+，只需要 Command Line Tools 自带的 `swift`（无需 Xcode）。

## 本地化

- 文案在 `Resources/<语言>.lproj/Localizable.strings`（`zh-Hans` 默认 + `en`），代码里通过
  `L(key, fallback)` / `LF(key, fallback, args...)` 读取，缺 key 或缺翻译时回退代码里的中文默认值。
- AppInstaller 通过 `app.json` 的 `resources: ["Resources"]` 把 `.lproj` 复制进 `apps/WebFilm.app/Contents/Resources/`，
  启动脚本再把 `WEBFILM_RESOURCES` 指向 `{APP_RESOURCES}`；直接运行二进制时回退到当前目录的 `Resources/`。
  （macOS 的「文稿」隐私权限会阻止从项目目录读取脚本/资源，所以不能依赖外部路径。）
- `PlayerKit` 不打包资源，通过 `PlayerStrings.lookup` 复用 WebFilm 的文案表（在 `WebFilmApp.init` 注入）。
- 临时切换语言：`WEBFILM_RESOURCES="$PWD/Resources" .build/release/WebFilm -AppleLanguages '(en)'`。

## 设置与运行时数据

- 设置用 `UserDefaults`（domain 跟随 `com.caojun.webfilm`）：自动下载、域名、栏目缓存/顺序/勾选、浮层透明度等。
- TMDb API Key **只保存在系统 Keychain**（service `com.caojun.webfilm.tmdb`，account `tmdb_api_key`），不支持环境变量；
  旧版本存在 UserDefaults 明文 plist 里的值会在首次启动时自动迁移并删除。
- 运行时数据在 `~/Library/Application Support/WebFilm/`：`history.json`（与 Android 端历史 JSON 结构兼容）、
  `history-sync.json`（删除标记与清空时间，供跨端合并使用）、`lanlink.json`（本机通道身份、长期密钥和已配对设备公钥，权限 0600）、
  `downloads/`（下载任务与分片）、系列缓存由 `MovieDb` 写入同目录。
- 局域网同步开关存在 `UserDefaults`（`webfilm.lan_sync_enabled`，默认关闭）。开启后监听 51888（占用时顺延）并通过 Bonjour 广播
  `_webfilm-sync._tcp`；`Support/Info.plist` 与 `app.json` 声明了本地网络用途和 Bonjour 服务，首次开启时系统会请求「本地网络」权限。
- 无线触摸板复用同一个服务和 `lanlink.json` 里的配对记录，不额外监听端口，也没有单独开关；关闭局域网同步即同时停用触摸板接收。
  鼠标模式通过 `CGEvent` 注入系统事件，首次使用需要在「系统设置 → 隐私与安全性 → 辅助功能」里允许 WebFilm；
  Mac 版设置里的「无线触摸板」卡片会显示授权状态，并提供「请求权限」和「打开辅助功能设置」快捷入口（授权后需重启 WebFilm）。
- TMDb API Key 只读 Keychain 里设置保存的 Key；不写进代码，也不读环境变量。

## 与 Android 版的差异

- 去掉 `traffic` 模块（macOS 没有按 App 统计移动/Wi-Fi 流量的公开 API）。
- 播放器由 Media3/ExoPlayer 换成系统 `AVPlayer`，只保留内置播放器；已移除网页播放器「App 内」和外部播放器选项（历史 `lastPlayer` 字段保留用于同步兼容）。
- 「打开即下载 / 只播本地」逻辑与 Android 一致：播放器只读本地缓存服务，不再直接播远端 m3u8；
  区别是 macOS 上用系统 `AVPlayer` + 本地 HTTP 服务实现边下边播。
- 内置播放器嵌在主窗口内（Android 是独立 Activity 全屏页），关闭后回到原生详情页。
- 栏目排序在 macOS 上用上下箭头按钮代替拖拽手柄；栏目上限固定为 8 个。
- 原生浏览使用 SwiftUI 导航栈进行页面切换。
- 底部导航栏浮层透明度、播放器标题栏透明度共用同一个设置值。
- macOS 端是局域网同步中心（服务端）：手机连上时把手机快照与 `history.json` 合并后返回；手机端新进度在下次连上时带回。
  只同步观看历史，视频文件/缓存/设置/栏目各管各的；删除/清空用时间戳墓碑，旧版本保存时会丢掉墓碑，两端都需要升级。
  自动发现不到（路由器 AP 隔离或屏蔽组播）时在手机端手动填这台 Mac 的 `IP:端口` 配对，仍走数字比对。
