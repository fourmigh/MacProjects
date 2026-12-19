# AppInstaller — 根目录应用安装器

原生 Swift/AppKit 小应用，放在本仓库根目录使用（构建产物 `MacProjects/AppInstaller.app`）。
两个作用：

1. **应用列表**：扫描根目录 `apps/*.app`，选中后点「打开」或双击启动，也可以在 Finder 中显示。
2. **集中打包安装**：选择一个项目目录（含 `app.json`），自动检查环境（必要时运行 setup）、生成 `.app`、
   ad-hoc 签名并写入 `apps/<AppName>.app`（覆盖旧版本，失败的临时目录不会破坏已有版本）。不写 `/Applications`。

## 构建安装器自己

只需要 Command Line Tools 自带的 `swiftc`，无其它依赖：

```bash
./app-installer/scripts/build.sh     # 在仓库根目录执行，生成/更新 ./AppInstaller.app
open AppInstaller.app
```

## 命令行模式

```bash
./AppInstaller.app/Contents/MacOS/AppInstaller --build eye-mouse   # 构建并安装到 apps/
./AppInstaller.app/Contents/MacOS/AppInstaller --list              # 列出 apps/ 已安装应用
./AppInstaller.app/Contents/MacOS/AppInstaller --help
```

`--build <目录>` 接受相对当前目录或绝对路径；旧命令末尾的 `--install` 会被忽略（兼容保留），构建结果始终写入 `apps/`。
`--list` 每行输出 `<应用名>\t<app 绝对路径>`；`--help` 打印命令行用法。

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
| `env` | 否 | 启动时导出的环境变量；值里的 `{ROOT}` 会替换成项目绝对路径 |
| `infoPlist` | 否 | 额外写入 `Info.plist` 的键值（字符串/布尔/数字）。关键字段由打包器最后写入，不会被覆盖 |
| `setup` | 否 | 环境不齐时依次执行的脚本（相对项目目录），用 `/bin/bash` 运行；PATH 已补上 Homebrew 路径 |
| `ready` | 否 | 判断环境是否齐全的相对路径列表；全部存在就跳过 `setup`，有缺失才运行 `setup` 并复查 |

构建和安装的流程：

1. 校验项目目录和 `app.json` 字段（应用名、Bundle ID、`entry`、`setup`/`ready` 路径等）。
2. 检查 `ready` 里的文件；有缺失就依次运行 `setup` 脚本（用 `/bin/bash`，PATH 自动补 Homebrew 路径）并复查。
3. 在 `apps/` 下的隐藏临时目录生成 `Contents/MacOS/<executable>`、`Info.plist`、`PkgInfo`；启动脚本写入项目绝对路径并 `exec` `entry`。
4. 用 `codesign --force --sign - --identifier <bundleId>` 做 ad-hoc 签名并 `codesign --verify --deep --strict` 校验。
5. 结束同 Bundle ID 的正在运行应用，把临时目录整体替换到 `apps/<AppName>.app`（替换失败会回滚，保留旧版本）。

`setup` 脚本可用环境：当前工作目录是项目目录，`PATH` 为 Homebrew 路径 + 系统路径。
