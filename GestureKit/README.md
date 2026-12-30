# GestureKit（macOS 共享库）

通用触控板手势识别与窗口全屏控制模块，独立 Swift Package，macOS 13+，不依赖具体应用或播放器。
负责识别手势、提供默认窗口动作并允许宿主覆盖，具体业务含义（调亮度、音量、快进、关闭播放器等）由宿主应用决定。

## 功能

- **`TrackpadGestureMonitor`**：局部监听 `scrollWheel`、`magnify`、鼠标移动/拖动/右键/双击，
  通过回调输出 `TrackpadScrollEvent`（已按物理手指方向补偿自然滚动）、`TrackpadMagnifyEvent`、
  双击回调（含前台全局双击）和用户活动回调；滚动/捏合回调可返回 `true` 消费事件。
- **`TrackpadTouchView`**：透明 NSView，读取原始触控板触摸的归一化位置（左右半边），识别单指原始双击，
  并识别三指上下滑（`onThreeFingerSwipe`，默认位移阈值 0.18，一次手势只触发一次）。
- **`ThreeFingerSwipeRecognizer`**：可复用的三指上下滑识别器，输入当前 touching 手指归一化坐标，
  供 `TrackpadTouchView` 等触摸视图使用。
- **`PinchFullScreenGesture`**：把 magnify 事件按阶段累计（默认阈值 0.20），张开进入窗口标准全屏、
  捏合退出全屏，一次手势只触发一次。
- **`WindowFullScreenObserver`**：监听指定窗口进入/退出全屏。
- **`GlobalTrackpadMonitor`**：通过 `CGEventTap` 全局监听触控板 `magnify` 手势与双指滚动事件（`NSEvent` 全局监听收不到手势事件；
  需要辅助功能权限），回调 `TrackpadMagnifyEvent` / `TrackpadScrollEvent`（均含 `modifierFlags`，可用于要求按住 Control 等修饰键才触发）；
  回调返回 `true` 时消费（吞掉）事件，前台应用不会再同时处理该手势。
- **`FrontmostFullScreenController`**：切换最前台应用窗口全屏；优先通过辅助功能 API 设置窗口的 `AXFullScreen`
  （焦点窗口 → 主窗口 → 第一个窗口），失败时兜底向前台应用发送 ⌃⌘F。
- **`FrontmostWindowController`**：最小化最前台应用窗口（`AXMinimized`，失败兜底 ⌘M）与关闭最前台应用窗口
  （点击窗口关闭按钮，失败兜底 ⌘W）。
- **`WindowGestureEngine`**：窗口手势引擎，识别双指张开/捏合（进入/退出全屏）与
  向下/向上滑（默认最小化窗口/关闭窗口；支持双指滚动事件与三指原始触摸）。
  默认阈值 0.20 / 120，0.6 秒防抖、一次手势只触发一次，支持消费事件与菜单开关。
  `requiredModifiers` 默认空集合（不需要按任何按键），可传入 `.control` 等要求手势 + 按键组合；
  不匹配时自动重置且不消费事件。
  默认目标 `FrontmostAppWindowTarget` 操作最前台应用窗口；也可传入 `LocalWindowTarget` 直接操作宿主自己的 `NSWindow`。
  `onAction` 允许宿主覆盖默认动作：返回 `true` 表示宿主动作已处理并跳过默认 `target`，返回 `false` 则继续执行默认动作。
- **`GlobalWindowGestureController`**：组合 `GlobalTrackpadMonitor` 与 `WindowGestureEngine` 的全局控制器，
  传入 `requiredModifiers`（默认空）即可获得「全局监听 + 修饰键 + 四个窗口手势」；`TrackpadGestures` 传入 `.control`。
- **`GesturePermissions`**：检查/申请「辅助功能」「输入监控」权限，并跳转到对应系统设置页。
- **SwiftUI 修饰符**：`view.pinchToToggleFullScreen(isEnabled: true)` 一行接入双指切换全屏。

## 使用

```swift
// Package.swift
.package(path: "../GestureKit")
.product(name: "GestureKit", package: "GestureKit")
```

```swift
import GestureKit

// SwiftUI 应用：给主视图加双指捏合切换全屏
ContentView()
    .pinchToToggleFullScreen(isEnabled: enabled)

// 需要完整手势事件时：
let monitor = TrackpadGestureMonitor()
monitor.onScroll = { event in true }         // 返回 true 消费事件
monitor.onMagnify = { event in true }
monitor.onDoubleClick = { ... }
monitor.onActivity = { ... }
monitor.install()

// 全局监听（菜单栏/后台工具，需要「输入监控」权限）：
let globalMonitor = GlobalTrackpadMonitor()
globalMonitor.onMagnify = { event in
    guard event.modifierFlags.contains(.control) else { return false }
    // 返回 true 消费该手势（前台应用不再缩放）；按需累计 event.magnification 后触发：
    Task { @MainActor in
        _ = FrontmostFullScreenController().setFrontmostWindowFullScreen(true)
    }
    return true
}
globalMonitor.install()

// 权限状态与申请：
let status = GesturePermissions.currentStatus() // accessibilityGranted / inputMonitoringGranted
if !status.allGranted {
    GesturePermissions.requestAccessibilityPrompt()
    GesturePermissions.requestInputMonitoringPrompt()
    GesturePermissions.openAccessibilitySettings()
    GesturePermissions.openInputMonitoringSettings()
}
```

### 窗口手势引擎（修饰键可选，默认无需按键）

```swift
// 全局控制器：默认不按修饰键；传 .control 则要求 Control + 手势
let controller = GlobalWindowGestureController(requiredModifiers: .control)
controller.isActionEnabled = { action in true }
controller.start()

// 或直接使用引擎：默认不需要修饰键，可加 requiredModifiers: .control
let engine = WindowGestureEngine()
engine.onAction = { action in
    print("triggered:", action)
    return false // false = 继续执行默认动作；true = 宿主已处理，跳过默认动作
}
engine.handleMagnify(event)   // 返回 true 表示消费事件
engine.handleScroll(scrollEvent)
engine.handleThreeFingerSwipe(.down) // 默认最小化窗口

// 普通窗口应用：直接操作自己的窗口（不需要全局监听/权限）
let localEngine = WindowGestureEngine(target: LocalWindowTarget(window: window))
localEngine.onAction = { action in
    if action == .closeWindow {
        // 例如关闭播放器会话而不是窗口
        return true
    }
    return false
}
localEngine.handleMagnify(localEvent)
```

窗口全屏统一走系统标准窗口全屏 `NSWindow.toggleFullScreen(nil)`，不使用自定义全屏控制器；
跨应用的最前台窗口全屏使用 `FrontmostFullScreenController`（AX `AXFullScreen` + ⌃⌘F 兜底）。
