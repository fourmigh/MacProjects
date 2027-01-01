# TrackpadGestures（触控板手势）

独立菜单栏常驻小工具（`LSUIElement`，不占 Dock），通过全局监听触控板手势对最前台应用执行操作。
当前内置全屏切换、最小化窗口、关闭窗口，后续触控板手势都按功能项扩展进来。

## 当前手势

四个手势的识别、**Control ⌃** 修饰键判断与全局事件监听都由共享库 [`GestureKit`](../GestureKit/README.md) 的
`GlobalWindowGestureController(requiredModifiers: .control)` 提供；本应用只传入修饰键配置并映射菜单开关：

- **全屏切换**：按住 **Control ⌃** 双指张开 → 最前台应用窗口进入全屏；双指捏合 → 退出全屏。
- **最小化窗口**：按住 **Control ⌃** 双指向下滑动 → 最小化最前台应用窗口。
- **关闭窗口**：按住 **Control ⌃** 双指向上滑动 → 关闭最前台应用窗口。
- 全屏累计捏合量阈值 0.20，最小化/关闭累计滚动位移阈值 120；一次手势只触发一次，并带 0.6 秒防抖。
- 按住 Control 时手势由本工具接管并吞掉，前台应用（如浏览器）不会同时缩放或滚动；
- 不按 Control 或关闭对应手势开关时，事件原样放行，前台应用可正常接收双指手势。

## 全屏实现顺序

1. 通过辅助功能（`AXUIElement`）读取最前台应用的焦点窗口（依次尝试 `AXFocusedWindow`、`AXMainWindow`、`AXWindows` 第一个）。
2. 设置窗口的 `AXFullScreen` 属性（进入为 true，退出为 false）；若当前状态已一致则直接成功。
3. 属性不可设置或设置失败时，兜底向前台应用发送系统标准全屏快捷键 **⌃⌘F**。
4. 当前应用自身在最前台（例如菜单打开时）或没有前台应用时直接忽略。

## 权限

在系统设置中手动开启（应用首次启动发现权限不齐会自动弹出带示意图的引导窗口，列出每一步该点哪里）：

- **输入监控**：系统设置 → 隐私与安全性 → 输入监控，用于全局监听触控板手势。
- **辅助功能**：系统设置 → 隐私与安全性 → 辅助功能，用于切换窗口全屏与发送兜底快捷键。

Bundle ID：`com.caojun.trackpadgestures`。授权后可能需要退出并重新打开应用；若输入监控未生效，可在菜单里点击「权限引导…」重新查看状态。重置权限让系统下次重新弹窗：

```bash
tccutil reset ListenEvent com.caojun.trackpadgestures
tccutil reset Accessibility com.caojun.trackpadgestures
tccutil reset All com.caojun.trackpadgestures
```

## 菜单栏

应用为纯菜单栏常驻（`.accessory` / `LSUIElement`），不占 Dock、不出现在 ⌘Tab；入口是菜单栏的双箭头图标，找不到时可用聚焦搜索「触控板手势 / TrackpadGestures」打开。

- **左键点击**菜单栏图标：显示或隐藏权限引导窗口；关闭窗口（红色关闭按钮、⌘W 或「完成」）仅隐藏不销毁，窗口实例复用，应用继续常驻菜单栏。
- **右键点击**（或 Control+点击）：弹出下拉菜单：
  - 「手势」分组：按功能项列出开关与提示（全屏切换、最小化窗口、关闭窗口，均需按住 ⌃），关闭后对应手势不响应。
  - 权限状态：已授权显示状态；未授权时点击可申请并跳转对应系统设置。
  - 「权限引导…」：打开权限引导窗口；每次手动启动应用或再次双击应用图标（聚焦搜索/AppInstaller 打开）也会显示该窗口。
  - 「退出触控板手势」：退出应用进程。

## 构建与运行

```bash
# 本地构建并运行（源码比二进制新时自动重新构建，含签名）
./scripts/run.sh

# 用仓库根目录的安装器构建到 apps/TrackpadGestures.app
./AppInstaller.app/Contents/MacOS/AppInstaller --build TrackpadGestures
open apps/TrackpadGestures.app
```

- 依赖 `Command Line Tools` 自带的 `swift`（macOS 13+）和同级共享库 [`GestureKit`](../GestureKit/README.md)。
- `scripts/setup.sh` 会先用 `plutil -lint` 校验所有 `.strings`，再以 release 构建并嵌入 `Support/Info.plist`；
  优先用本地签名证书 `Caojun Local Code Signing`（可通过 `TRACKPADGESTURES_CODESIGN_IDENTITY` 或 `CODESIGN_IDENTITY` 指定），找不到则回退 ad-hoc。
- `app.json` 设置 `bundleExecutable: true`，安装器会直接把可执行文件复制进 App 包（而不是生成 shell 启动脚本），
  否则通过 LaunchServices 打开时 macOS 不会显示菜单栏状态项；`resources` 会把 `Resources/` 复制进 App 包，
  运行时通过 `Bundle.main.resourceURL` 定位文案与示意图目录（开发时仍可用 `TRACKPADGESTURES_RESOURCES` 指定）。

## 本地化

文案资源在 `Resources/zh-Hans.lproj/` 与 `Resources/en.lproj/` 下的 `Localizable.strings` 和 `InfoPlist.strings`；
权限引导示意图在 `Resources/Tutorial/<语言>/`（由 `scripts/generate-tutorial-images.swift` 生成，可改脚本后重新运行）。
默认语言为简体中文，缺 key 或缺翻译时回退到代码里的中文默认值；带变量文案使用 `%1$@` 等位置参数。
改完文案需重新运行构建；临时切换语言可在调试二进制前加 `-AppleLanguages '(en)'` / `-AppleLanguages '(fr)'`（未翻译语言回退中文）。
新增 key 时请同步更新 `zh-Hans` 与 `en` 两套 `Localizable.strings`。

## 扩展新手势

1. 先在共享库 `GestureKit` 的 `WindowGestureEngine` 里扩展手势识别与动作（以及 `WindowGestureTarget` 的执行逻辑），
   通过 `requiredModifiers` 支持可选的按键组合，默认不要求修饰键，这样其他应用也能复用。
2. 在 `Sources/TrackpadGestures/AppState.swift` 的 `GestureFeature` 枚举里新增对应菜单项文案，并在
   `isGestureActionEnabled(_:)` 里映射开关；全局监听、Control 判断在 `GlobalWindowGestureController` 中处理，
   应用代码无需再写手势/按键判断。
3. 在 `Resources/zh-Hans.lproj/Localizable.strings` 和 `Resources/en.lproj/Localizable.strings` 添加对应文案，
   保持代码里的中文默认值与 `zh-Hans` 一致。
4. 菜单栏会根据 `GestureFeature.allCases` 自动生成开关项，权限引导无需改动。

## 排错

- **手势没反应**：确认菜单里对应手势开关已打开、输入监控已授权；若刚授权，退出并重新打开应用。
- **窗口没全屏**：确认辅助功能已授权；部分应用不支持 `AXFullScreen`，会走 ⌃⌘F 兜底，若仍无反应请确认该应用支持系统全屏。
- **前台应用仍同时缩放了**：确认菜单里「全屏切换（按住 ⌃）」开关已打开且辅助功能权限有效；按住 Control 时本工具会吞掉 zoom 手势事件，不按 Control 时保持浏览器默认缩放。
