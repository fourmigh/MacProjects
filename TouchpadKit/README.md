# TouchpadKit（macOS）

Android 手机无线触摸板的 Mac 接收端：复用 [`LanLink`](../LanLink/README.md) 的加密持久会话，
把手机发来的动作帧转换成播放器手势、窗口操作和系统鼠标事件。

独立 Swift Package，不把触摸板逻辑写进 WebFilm 主程序。WebFilm 只需要注册路由并把当前
`PlayerHost.shared.session` 交给执行器。

## 功能

- **播放器手势**：调亮度/音量、快进快退预览与提交、暂停/播放；
- **窗口动作**：进入/退出全屏、最小化窗口、关闭播放器；
- **鼠标模式**：移动系统光标、左键/右键单击、双指滚动；
- **加密接收**：在 `LanLinkServer` 上注册 `touchpad/control` 持久会话路由，只接收已配对设备；
- **配置协商**：通过 `touchpad/config` 告诉手机端当前快进时长和支持的动作列表；
- **可测试**：协议解码、配置协商、动作执行和 LanLink 会话路由都有独立自测，不依赖 WebFilm。

## 工程结构

```
TouchpadKit/
├── Package.swift
├── Sources/TouchpadKit/
│   ├── TouchpadProtocol.swift        # 与 Android TouchpadCodec 逐字节一致的解码器
│   ├── TouchpadConfig.swift          # touchpad/config 配置模型与当前默认值
│   ├── TouchpadActionExecutor.swift  # 动作 → 播放器/窗口/鼠标
│   ├── TouchpadMouseInjector.swift   # CGEvent 移动、点击、滚动
│   ├── TouchpadWindowControlling.swift # 全屏/最小化/关闭窗口
│   └── TouchpadService.swift         # LanLink 路由注册与主线程派发
└── Tests/TouchpadKitSelfTest/main.swift
```

## 接入 WebFilm

```swift
import TouchpadKit

let executor = TouchpadActionExecutor(
    playerProvider: { PlayerHost.shared.session },
    windowProvider: {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first
    },
    closePlayer: { PlayerHost.shared.close() }
)
TouchpadService(executor: executor).register(on: server)
```

`TouchpadService.register(on:)` 等价于：

```swift
server.register(route: TouchpadProtocol.configRoute) { _ in
    try TouchpadConfig.current.encode()
}
server.registerNotify(route: TouchpadProtocol.route) { request in
    guard let action = try? TouchpadProtocol.decode(request.payload) else { return }
    Task { @MainActor in executor.execute(action) }
}
```

- 路由名固定为 `touchpad/control`，只接收单向 NOTIFY 帧，不返回响应；
- `touchpad/config` 普通 request 返回当前配置，手机端在建立会话前拉取一次；
- 同一个 `LanLinkServer` 可以同时注册 `history/sync`（普通 request）和触摸板路由；
- 手机必须先在 WebFilm 的「观看历史同步」里与这台 Mac 配对；
- WebFilm 在 `HistorySyncService.attach` 里挂接，触摸板复用同一个加密服务和已配对设备列表。

## 配置协商

`touchpad/config` 返回 JSON：

```json
{
  "protocolVersion": 1,
  "seekRangeSeconds": 120,
  "supportedActions": [
    "brightnessDelta", "volumeDelta", "seekBegin", "seekMove", "seekEnd",
    "playPause", "fullScreen", "minimizeWindow", "closeWindow",
    "mouseMove", "leftClick", "rightClick", "mouseScroll"
  ]
}
```

- `seekRangeSeconds`：整屏宽度对应的快进/快退时长。Android 用它显示手势提示；Mac 的
  `TouchpadActionExecutor.defaultSeekRangeMs` 也直接取 `TouchpadConfig.current`，两端不再各写常量；
- `supportedActions`：Mac 支持的动作名，Android 控制器会过滤掉不支持的动作；
- 修改默认值只需改 `TouchpadConfig.current`（或 `TouchpadService(config:)` 注入自定义配置）；
- 动作帧格式与动作类型仍是 `TouchpadProtocol` 的协议契约，新增动作类型仍需两端一起升级版本。

## 动作语义

| 动作 | 参数 | Mac 行为 |
|---|---|---|
| `brightnessDelta` | float，整屏高度对应 1.0 | 调整播放器遮罩亮度 |
| `volumeDelta` | float，整屏高度对应 1.0 | 调整播放器音量 |
| `seekBegin` | 无 | 记录当前进度，开始预览 |
| `seekMove` | ratio -1..1，整屏宽度对应 `seekRangeSeconds`（默认 120 秒） | 更新进度提示，暂不跳转 |
| `seekEnd` | bool commit | commit=true 时跳到预览位置，否则保持原进度 |
| `playPause` | 无 | 暂停/播放（强制切换，与 Mac 双击手势的去重逻辑无关） |
| `fullScreen` | bool enter | 进入/退出全屏 |
| `minimizeWindow` | 无 | 最小化宿主窗口 |
| `closeWindow` | 无 | 关闭播放器（窗口保留） |
| `mouseMove` | dx, dy（归一化，右/下为正） | 相对移动系统光标 |
| `leftClick` / `rightClick` | 无 | 系统左键/右键单击 |
| `mouseScroll` | dx, dy（归一化，右/下为正） | 系统滚动 |

鼠标增量按主屏逻辑尺寸映射：`mouseMove` 满屏横向/纵向移动约等于铺满主屏；
`mouseScroll` 默认乘 1.5 倍，滚动更跟手。可通过 `CGEventMouseInjector.movementScale` /
`scrollScale` 调整。

## 线协议

与 Android `TouchpadCodec` 完全一致：大端，byte 0 为版本（当前 1），byte 1 为动作类型，
之后是参数（float32 或单字节 bool），无参数动作到此结束。

| 类型 | 动作 | 参数 |
|---|---|---|
| `0x01` | `brightnessDelta` | float32 |
| `0x02` | `volumeDelta` | float32 |
| `0x03` | `seekBegin` | 无 |
| `0x04` | `seekMove` | float32 ratio |
| `0x05` | `seekEnd` | bool |
| `0x06` | `playPause` | 无 |
| `0x07` | `fullScreen` | bool |
| `0x08` | `minimizeWindow` | 无 |
| `0x09` | `closeWindow` | 无 |
| `0x0A` | `mouseMove` | float32 dx + float32 dy |
| `0x0B` | `leftClick` | 无 |
| `0x0C` | `rightClick` | 无 |
| `0x0D` | `mouseScroll` | float32 dx + float32 dy |

解码遇到未知版本、未知动作、长度不符或非法 bool 会抛 `TouchpadProtocolError`；
`TouchpadService` 会丢弃该帧，连接保持可用。

## 权限

- **辅助功能**：鼠标注入通过 `CGEvent` 发送到系统，需要给 WebFilm 开启
  「系统设置 → 隐私与安全性 → 辅助功能」。没有权限时系统会静默忽略鼠标事件，
  播放器和窗口动作不受影响。
- **本地网络**：由 WebFilm 的 LanLink 服务统一声明，首次开启同步/触摸板时系统会请求。

## 自测

命令行工具链不带 XCTest，用独立可执行程序：

```bash
cd TouchpadKit
swift run TouchpadKitSelfTest
```

覆盖协议全部动作与非法帧、配置 JSON 编解码、执行器播放器/窗口/鼠标动作、鼠标坐标与滚动映射，
以及真实 `LanLinkServer` + `LanLinkClient` 配对后的配置协商和会话路由（含非法帧后连接仍可用）。

## 限制

- 鼠标事件操作整个 macOS 光标，不局限于 WebFilm 窗口；
- 光标坐标按主显示器换算，多显示器暂不单独处理；
- 播放器相关动作只在 WebFilm 正在播放时生效，窗口和鼠标动作始终可用。
