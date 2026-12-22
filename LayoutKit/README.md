# LayoutKit（macOS 共享库）

统一的界面尺寸计算模块：根据窗口大小按比例缩放按钮、输入框、字体、间距、圆角等控件尺寸，
用黄金比例（φ≈1.618）组织字阶与卡片间距；播放器界面使用单独的 `playerScale`，放大比例约为普通界面的一半。

## 使用

```swift
// Package.swift
.package(path: "../LayoutKit")
.product(name: "LayoutKit", package: "LayoutKit")
```

```swift
import LayoutKit

// 窗口尺寸变化时更新（例如 GeometryReader 的 size）
LayoutMetrics.shared.update(windowSize: geo.size)

// 视图中观察并取尺寸
@ObservedObject var layout = LayoutMetrics.shared
Text("标题").layoutFont(.headline)
Button("保存") { ... }
    .frame(height: layout.controlHeight())
    .padding(.horizontal, layout.padding(12))

// 播放器界面
Text("标题").layoutFont(.headline, player: true)
.frame(height: layout.controlHeight(player: true))
```

## 缩放规则

- 基准窗口：`1180×780`
- `appScale = clamp(sqrt((w/1180) * (h/780)), 0.85, 1.8)`
- `playerScale = 1 + (appScale - 1) * 0.5`（方案 B：放大比例约为普通界面的一半）
- 普通界面控件尺寸 = 基准值 × `appScale`；播放器界面 = 基准值 × `playerScale`
- 字阶：标题约 `body × φ`，卡片内边距/间距基准按黄金比例常数组织
