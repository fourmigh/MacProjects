# AppInstaller — 根目录应用安装器

原生 Swift/AppKit 小应用，放在本仓库根目录使用（构建产物 `MacProjects/AppInstaller.app`）。
它以菜单栏常驻模式运行（`.accessory` / `LSUIElement`，不在 Dock 和 Cmd+Tab 显示），顶部菜单栏图标是单色模板
SF Symbol `shippingbox`：

- 左键点击菜单栏图标：显示/隐藏主窗口；
- 右键点击：直接列出可安装的应用（共享库和无 `app.json` 的文件夹不列出）：
  - 已是最新的应用点击直接打开；
  - 标记「需更新」的应用点击后菜单保持打开，先在后台构建，该项整行背景显示进度和当前阶段
    （如「EyeMouse · 签名 EyeMouse.app…」），完成后自动关闭菜单并打开应用；构建期间按 Esc 或点别处关闭菜单不会中断构建，
    再次右键仍能看到进度，菜单栏图标同时切换为构建中状态；
  - 构建失败时关闭菜单、弹出告警，日志保留在主窗口；
  - 菜单底部是「退出应用安装器」；
- 关闭主窗口只是隐藏，进程继续常驻菜单栏，只有菜单栏右键「退出应用安装器」才结束。

窗口左边直接列出根目录下的项目文件夹（跳过隐藏目录、`apps/`、`app-installer/` 自身和 `*.app`），选中文件夹后右边显示版本状态和主按钮：

- 没有 `app.json` 的文件夹：显示提示，不提供操作按钮。
- 没有 `app.json` 但包含 `Package.swift` 的文件夹（共享 Swift Package，如 `PlayerKit/`、`MovieDb/`）：显示「共享库」说明，不提供构建按钮。
- 还没构建过、缺少构建记录，或源码指纹与 App 不一致（“代码比 App 新”）：显示 **构建并安装**。
- 代码与 `apps/<AppName>.app` 的构建记录一致：显示 **打开**（双击列表行也可以打开）。

构建时会自动检查 `app.json` 里的 `ready`，不齐则运行 `setup`，然后生成 `.app`、写入源码指纹构建戳、
ad-hoc 签名并替换 `apps/<AppName>.app`（失败的临时目录不会破坏已有版本）。不写 `/Applications`。

## 构建安装器自己

只需要 Command Line Tools 自带的 `swiftc`，无其它依赖：

```bash
./app-installer/scripts/build.sh     # 在仓库根目录执行，生成/更新 ./AppInstaller.app
open AppInstaller.app
```

## 本地化

界面、弹窗、日志和命令行输出按根目录 README 的「文字国际化规范」处理，默认语言为简体中文：

- 文案资源在 `app-installer/Resources/<语言>.lproj/`：`Localizable.strings` 放界面、状态、报错和命令行文案，`InfoPlist.strings` 放应用显示名；目前有 `zh-Hans`（默认）和 `en`。
- `build.sh` 编译后会用 `plutil -lint` 校验每个 `.strings`，再把 `*.lproj` 拷进 `AppInstaller.app/Contents/Resources/`；改完文案要重新运行 `build.sh`。
- 代码里用 `L("key", "中文默认值")` 取文案，带变量用 `LF("key", "…%1$@…", 参数)`；新增 key 时同步更新所有语言的 `Localizable.strings`，并保证中文值与代码默认值一致。
- 临时验证其他语言：`./AppInstaller.app/Contents/MacOS/AppInstaller -AppleLanguages '(en)' --help`（换成 `fr` 可验证回退中文）。

## 本地代码签名证书

本机没有 Apple Developer ID 时，可以创建一张本地自签名代码签名证书（例如 `Caojun Local Code Signing`），
用来稳定 `codesign` 的 `Identifier` 和证书根指纹，减少重编译后读取 Keychain 时反复弹授权窗。
证书生成、信任、备份、多应用共用（同一证书 + 每个应用自己的 `--identifier`）以及注意事项见根目录
[`README.md`](../README.md#本地代码签名证书macos通用) 的「本地代码签名证书」章节。

`app-installer` 自身的打包脚本会优先使用环境变量 `CODESIGN_IDENTITY`，否则自动查找
`Caojun Local Code Signing`，都没有时回退 ad-hoc 签名。通过 `app.json` 打包的 Swift 应用需要在各自
`setup` 脚本里签名真正运行的可执行文件（`.build/release/<App>`），因为外层 `.app` 里只是启动脚本；
WebFilm 的 `scripts/setup.sh` 已经按这个约定实现。切换签名身份后，旧的 Keychain 条目需要删除并重新保存 Key。

## 命令行模式

```bash
./AppInstaller.app/Contents/MacOS/AppInstaller --build eye-mouse   # 构建并安装到 apps/
./AppInstaller.app/Contents/MacOS/AppInstaller --list              # 列出根目录项目文件夹、状态、App 名
./AppInstaller.app/Contents/MacOS/AppInstaller --help
```

`--build <目录>` 接受相对当前目录或绝对路径；旧命令末尾的 `--install` 会被忽略（兼容保留），构建结果始终写入 `apps/`。
`--list` 每行输出 `<文件夹名>\t<状态>\t<App 名>`；`--help` 打印命令行用法。

## 项目 `app.json` 约定

以后新项目要装进 `apps/`，只需在项目目录放一个 `app.json`，不用再写 `make_app.sh`：

```json
{
  "appName": "EyeMouse",
  "bundleId": "com.caojun.eyemouse",
  "executable": "EyeMouse",
  "version": "0.1.0",
  "buildVersion": "1",
  "minSystemVersion": "12.0",
  "entry": [".venv/bin/python", "-m", "eye_mouse.main"],
  "env": {
    "PYTHONPATH": "{ROOT}",
    "PYTHONUNBUFFERED": "1"
  },
  "infoPlist": {
    "NSCameraUsageDescription": "EyeMouse 需要用摄像头……"
  },
  "setup": ["scripts/setup.sh"],
  "ready": [".venv/bin/python", "models/face_landmarker.task"]
}
```

| 字段 | 必填 | 说明 |
|---|---|---|
| `appName` | 是 | 应用名，也是生成目录 `apps/<appName>.app` 的名字（不能含 `/`、`:` 或以前导 `.` 开头） |
| `bundleId` | 是 | `CFBundleIdentifier`，也作为 ad-hoc 签名 identifier |
| `executable` | 否 | `Contents/MacOS/` 下启动脚本名，默认等于 `appName` |
| `version` / `buildVersion` | 否 | `CFBundleShortVersionString` / `CFBundleVersion`，默认 `0.1.0` / `1` |
| `minSystemVersion` | 否 | `LSMinimumSystemVersion`，默认 `12.0` |
| `entry` | 是 | 启动命令数组；第一个元素是项目内相对路径（或绝对路径）的可执行文件，后面是参数 |
| `env` | 否 | 启动时导出的环境变量；值里的 `{ROOT}` 替换成项目绝对路径，`{APP_RESOURCES}` 替换成 App 包内 `Contents/Resources` 路径 |
| `infoPlist` | 否 | 额外写入 `Info.plist` 的键值（字符串/布尔/数字，以及由它们组成的数组/字典，如 `NSAppTransportSecurity`）。关键字段由打包器最后写入，不会被覆盖 |
| `resources` | 否 | 项目内相对路径列表；构建时把文件/目录内容复制进 App 包的 `Contents/Resources/`（用于 `.lproj` 等运行时资源）。在 App 内用 `{APP_RESOURCES}` 定位 |
| `setup` | 否 | 环境不齐时依次执行的脚本（相对项目目录），用 `/bin/bash` 运行；PATH 已补上 Homebrew 路径 |
| `ready` | 否 | 判断环境是否齐全的相对路径列表；全部存在就跳过 `setup`，有缺失才运行 `setup` 并复查 |
| `alwaysRunSetup` | 否 | 设为 `true` 时每次构建都先运行 `setup`（用于需要在构建时重新编译二进制的 Swift/Python 项目） |
| `bundleExecutable` | 否 | 设为 `true` 时直接把 `entry` 的唯一可执行文件复制进 `Contents/MacOS/`（不生成启动脚本），适用于菜单栏应用等需要作为真正 `.app` 运行的应用；此时忽略 `env`，外层 App 优先用本地证书 `Caojun Local Code Signing` 签名以保持权限稳定 |

构建和安装的流程：

1. 校验项目目录和 `app.json` 字段（应用名、Bundle ID、`entry`、`setup`/`ready` 路径等）。
2. 检查 `ready` 里的文件；有缺失就依次运行 `setup` 脚本（用 `/bin/bash`，PATH 自动补 Homebrew 路径）并复查。
3. 在 `apps/` 下的隐藏临时目录生成 `Contents/MacOS/<executable>`、`Info.plist`、`PkgInfo`，把 `resources` 列出的内容复制进 `Contents/Resources/`；启动脚本写入项目绝对路径并 `exec` `entry`。
   `env` 里可以用 `{ROOT}` 和 `{APP_RESOURCES}`（App 包内 `Contents/Resources`）。
4. 在 `Contents/Resources/build-info.json` 写入构建戳：`sourceFingerprint`（对 `app.json`、代码、脚本、`requirements.txt` 等文件内容做的 SHA-256，
   排除 `.venv/`、`venv/`、`__pycache__/`、`models/`、`.git/`、隐藏文件、`README*.md`、日志、`.app`；
   Swift 项目通过 `Package.swift` 里的 `.package(path: ...)` 引用的本地共享库也会一并纳入）、
   `projectPath`、`appName`、`bundleId`、`builtAt`。界面用当前源码指纹与它比较来判断“代码比 App 新”；
   没有构建戳的旧 `.app` 会显示“需要重新构建”。
5. 用 `codesign --force --sign - --identifier <bundleId>` 做 ad-hoc 签名（覆盖构建戳等所有资源）并用 `codesign --verify --deep --strict` 校验。
6. 结束同 Bundle ID 的正在运行应用，把临时目录整体替换到 `apps/<AppName>.app`（替换失败会回滚，保留旧版本）。

`setup` 脚本可用环境：当前工作目录是项目目录，`PATH` 为 Homebrew 路径 + 系统路径。
