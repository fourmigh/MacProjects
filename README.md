# MacProjects

我这台 Mac 上的小工具 / 小实验集合，一个子目录一个项目。

- 公共内容（本机环境、项目索引、权限入口、目录约定）只写在这份 README。
- 每个项目的安装、用法、参数、排错等具体内容写在各项目的 `README.md`。

## 本机环境速查

| 项目 | 值 |
|---|---|
| 机型 | MacBook Air（Apple Silicon，arm64） |
| 系统 | macOS 27.2.1 |
| 屏幕 | 内置 Liquid Retina，2880×1864 物理 / **1710×1107 pt 逻辑**（单屏） |
| 摄像头 | 内置「MacBook Air 的相机」 |
| Homebrew | `/opt/homebrew` |
| Python | 系统 3.9（不要用）；Homebrew `python@3.13` → `/opt/homebrew/opt/python@3.13/bin/python3.13` |

## 项目列表

| 目录 | 说明 | 状态 |
|---|---|---|
| [`app-installer/`](app-installer/README.md) | 根目录应用安装器：列出项目文件夹，比较代码与 App 版本，按状态显示“构建并安装”或“打开” | 可用 |
| [`eye-mouse/`](eye-mouse/README.md) | 用内置摄像头追踪眼球，让视线控制鼠标光标移动 | 可用（只移动光标） |
| [`llm-compare/`](llm-compare/README.md) | 本地 Ollama 与 OpenCode 云端模型并排对比：同时提问、流式/整段回复、耗时与速度数据 | 可用 |

## 根目录应用安装器（通用）

本仓库的小工具统一由根目录的 `AppInstaller.app` 构建和启动，不往 `/Applications` 拷贝：

```bash
./app-installer/scripts/build.sh     # 生成/更新 AppInstaller.app（源码在 app-installer/）
open AppInstaller.app                # 左侧列项目文件夹；右侧按“代码是否比 App 新”显示 构建并安装 / 打开

# 也可以用命令行：
./AppInstaller.app/Contents/MacOS/AppInstaller --build eye-mouse
./AppInstaller.app/Contents/MacOS/AppInstaller --list    # 列出项目文件夹与状态
```

- 构建产物放在根目录 `apps/<AppName>.app`（git 忽略）；装好后可直接 `open apps/<AppName>.app`。
  打包时会在 App 内写入源码指纹构建戳；界面据此判断仓库里代码有没有比 App 新。
- 每个需要打包的项目只写一个 `app.json` 声明名称、Bundle ID、入口、环境变量、权限说明和 setup/ready，
  不再各自维护 `make_app.sh`。详细字段见 [`app-installer/README.md`](app-installer/README.md)。
- 安装器会先检查 `app.json` 里的 `ready` 文件，不齐时自动跑 `setup` 脚本，再统一生成 `.app`、ad-hoc 签名并校验，
  先结束同 Bundle ID 的运行中应用，再用临时目录整体替换 `apps/` 里的旧版本；构建失败不会破坏已有版本。
- 命令行 `--build <目录>` 末尾的旧参数 `--install` 会兼容忽略；`--list` 查看项目文件夹及构建状态，`--help` 查看用法。

## 系统权限入口（通用）

权限按 App 分别授予，在系统设置里手动开启：

- **摄像头**：系统设置 → 隐私与安全性 → 摄像头
- **辅助功能**（模拟点击、全局按键监听等才需要）：系统设置 → 隐私与安全性 → 辅助功能
- **输入监控**（全局事件监听才需要）：系统设置 → 隐私与安全性 → 输入监控
- **屏幕录制**：系统设置 → 隐私与安全性 → 屏幕录制

重置某个 App 的权限，让它下次重新弹窗（把 `<bundle-id>` 换成具体项目的 Bundle ID，各项目 README 里会写）：

```bash
tccutil reset Camera <bundle-id>
tccutil reset All <bundle-id>
```

> 公共注意：直接在 OpenCode.app 的 shell 里访问摄像头会被系统拒绝——OpenCode.app 的 Info.plist 没有 `NSCameraUsageDescription`。需要相机的程序要自己打包成带该字段的 `.app`，或从 Terminal.app 启动。

## 约定

- 每个子项目目录里放自己的 `README.md`、`requirements.txt`、启动脚本；要打包成 `.app` 的项目放一个 `app.json`，不再各写构建脚本。
- 项目专属内容（安装、用法、调参、权限细节、故障排查）写在各自 README，不写进根 README。
- 虚拟环境 `.venv/`、构建产物 `.app/`、下载的大模型文件不进 git（见各目录 `.gitignore`）；根目录的 `AppInstaller.app/` 和 `apps/` 也不进 git。
- 运行时数据和日志不放在仓库里：`~/Library/Application Support/<App>/` 和 `~/Library/Logs/`。
- 新增项目后在上面的「项目列表」里加一行。
