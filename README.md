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

| 目录 | 类型 | 说明 | 状态 |
|---|---|---|---|
| [`app-installer/`](app-installer/README.md) | 应用 | 根目录应用安装器：列出项目文件夹，比较代码与 App 版本，按状态显示“构建并安装”或“打开” | 可用 |
| [`eye-mouse/`](eye-mouse/README.md) | 应用 | 用内置摄像头追踪眼球，让视线控制鼠标光标移动 | 可用（只移动光标） |
| [`llm-compare/`](llm-compare/README.md) | 应用 | 本地 Ollama 与 OpenCode 云端模型并排对比：同时提问、流式/整段回复、耗时与速度数据 | 可用 |
| [`WebFilm/`](WebFilm/README.md) | 应用 | 原生 macOS 影视客户端：后台解析站点数据 + 原生栏目/搜索/详情 + 观看历史 + AVPlayer 内置播放器 + HLS 下载 | 可用 |
| [`PlayerKit/`](PlayerKit/README.md) | 共享库 | Swift Package：观看历史、默认播放器设置、AVPlayer 播放窗口、HLS 下载与本地播放服务 | 共享库 |
| [`KeychainKit/`](KeychainKit/README.md) | 共享库 | Swift Package：系统 Keychain 读写与 UserDefaults 明文迁移，供各应用复用 | 共享库 |
| [`LayoutKit/`](LayoutKit/README.md) | 共享库 | Swift Package：按窗口尺寸与黄金比例统一缩放控件、字体、间距；播放器使用较缓的缩放比例 | 共享库 |
| [`GestureKit/`](GestureKit/README.md) | 共享库 | Swift Package：通用触控板手势识别（滚动/捏合/双击/原始触摸）、全局监听、权限与窗口全屏切换，供各应用复用 | 共享库 |
| [`TrackpadGestures/`](TrackpadGestures/README.md) | 应用 | 全局菜单栏触控板手势工具：按住 Control 双指张开/捏合切换最前台应用窗口全屏，可扩展更多手势 | 可用 |
| [`MovieDb/`](MovieDb/README.md) | 共享库 | Swift Package：TMDb 系列电影查询、标题清洗与本地缓存 | 共享库 |
| [`LanLink/`](LanLink/README.md) | 共享库 | Swift Package：局域网加密通道（Bonjour 广播、数字比对配对、长期公钥固定、AES-256-GCM 路由收发），与 Android 版线协议一致；WebFilm 用它与手机同步观看历史 | 共享库 |
| [`TouchpadKit/`](TouchpadKit/README.md) | 共享库 | Swift Package：接收 Android 无线触摸板的加密动作帧，转换为播放器手势、窗口操作与系统鼠标事件；WebFilm 用它在 Mac 端接收触摸板控制 | 共享库 |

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
- `AppInstaller.app` 自身常驻顶部菜单栏（不显示 Dock 图标）：左键点图标显示/隐藏窗口，右键直接列出应用列表——
  点击直接打开，代码有更新时菜单保持打开并在该应用项的背景显示构建进度，完成后自动打开；关闭主窗口不退出进程。
- 每个需要打包的项目只写一个 `app.json` 声明名称、Bundle ID、入口、环境变量、权限说明和 setup/ready，
  不再各自维护 `make_app.sh`。详细字段见 [`app-installer/README.md`](app-installer/README.md)。
- 根目录下没有 `app.json`、但包含 `Package.swift` 的目录会被识别为「共享库」（如 `PlayerKit/`、`MovieDb/`），
  只展示状态，不提供构建按钮；它们由同级应用通过本地 Swift Package 依赖。
- 安装器会先检查 `app.json` 里的 `ready` 文件，不齐时自动跑 `setup` 脚本，再统一生成 `.app`、ad-hoc 签名并校验，
  先结束同 Bundle ID 的运行中应用，再用临时目录整体替换 `apps/` 里的旧版本；构建失败不会破坏已有版本。
- 命令行 `--build <目录>` 末尾的旧参数 `--install` 会兼容忽略；`--list` 查看项目文件夹及构建状态，`--help` 查看用法。
- 在 OpenCode 的项目会话里也可以输入 `/install`（由 [opencode-toolkit](https://github.com/fourmigh/opencode-toolkit) 提供）：自动找到本仓库的 `AppInstaller.app` 构建当前项目到 `apps/`，成功后默认 `open` 打开；`/install --no-open` 只安装不打开。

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

## 本地代码签名证书（macOS，通用）

本机编译的 SwiftPM 二进制默认是 ad-hoc 签名，`codesign -d -r-` 里的 designated requirement 是
`cdhash H"..."`，每次重新构建都会变；读取 Keychain 时（例如 WebFilm 的 TMDb Key）macOS 可能因此反复弹出
「xxx 想访问钥匙串中的密钥」。使用一张固定的**本地自签名代码签名证书**签名，可以让 `Identifier` 和证书根指纹稳定，
同一个应用重新编译后 Keychain 授权更容易保持有效。

> 注意：自签名证书没有 Apple Team ID，Keychain 的 partition 仍可能按 cdhash 判断；如果实测重编译后仍弹窗，
> 可以点「始终允许」，或改用付费的 Apple Developer ID 证书。自签名只在本机受信任，不能分发给别人，也不能公证。

### 生成证书（钥匙串访问，推荐）

1. 打开「钥匙串访问」（Keychain Access），选中「登录」钥匙串。
2. 菜单：**钥匙串访问 → 证书助理 → 创建证书…**
3. 填写：
   - 名称：`Caojun Local Code Signing`（仓库脚本默认按这个名字自动查找）
   - 身份类型：`自签名根证书`（Self Signed Root）
   - 证书类型：`代码签名`（Code Signing）
   - 勾选「让我覆盖这些默认值」，有效期按需要设置（例如 3650 天，或用下面 openssl 命令设 100 年）
4. 创建完成后，双击该证书 → 展开「信任」→「使用此证书时」选 **始终信任**，输入登录密码确认。
5. 验证身份可用：

```bash
security find-identity -v -p codesigning
# 应出现 "Caojun Local Code Signing" 且 valid identities found 至少 1 个
```

也可以用 `openssl` 生成 100 年有效期的证书（再用 `security import` 导入登录钥匙串并设置信任）：

```bash
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout key.pem -out cert.pem -days 36500 \
  -subj "/CN=Caojun Local Code Signing/O=Caojun Local/OU=LOCALTEAM1" \
  -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
  -addext "keyUsage=critical,digitalSignature,keyCertSign" \
  -addext "extendedKeyUsage=codeSigning"
openssl pkcs12 -export -out cert.p12 -inkey key.pem -in cert.pem \
  -name "Caojun Local Code Signing" -passout pass:你的密码
security import cert.p12 -k "$HOME/Library/Keychains/login.keychain-db" \
  -P 你的密码 -T /usr/bin/codesign -T /usr/bin/security
security add-trusted-cert -r trustRoot -p codeSign \
  -k "$HOME/Library/Keychains/login.keychain-db" cert.pem
```

证书和私钥保存在 `~/Library/Keychains/login.keychain-db`，请另外导出 `.p12` 备份，**不要把私钥或 `.p12` 放进仓库**。
X.509 证书不存在字面上的「永久」，100 年有效期在本地使用场景下已经等同于永久。

### 多应用共用约定

- **同一张证书可以给这台 Mac 上所有应用签名**，每个应用只需要用自己的 bundle id 作为 `--identifier` 区分：
  `WebFilm -> com.caojun.webfilm`，其他项目同理。
- 签名的对象是真正运行的可执行文件（SwiftPM 项目是 `.build/release/<App>`）；AppInstaller 生成的外层
  `.app` 只是启动脚本和资源壳，两者可以分别签名（AppInstaller 也支持用同一张证书签名外层 App）。
- 仓库脚本的约定：优先读环境变量 `CODESIGN_IDENTITY`（项目脚本也支持 `WEBFILM_CODESIGN_IDENTITY`），
  否则自动在 `security find-identity -v -p codesigning` 里查找 `Caojun Local Code Signing`，找不到就回退 ad-hoc。
- 签名后的常用检查：

```bash
codesign -dv --verbose=4 <可执行文件>
codesign -d -r- <可执行文件>
codesign --verify --strict --verbose=2 <可执行文件>
```

- 如果项目使用 Keychain 保存 API Key（如 WebFilm + KeychainKit），**切换签名后旧 Keychain 条目仍是旧签名创建的**，
  建议先删除再重新保存，让新条目绑定当前签名：

```bash
security delete-generic-password -s "com.caojun.webfilm.tmdb" -a "tmdb_api_key"
```

- 如果以后要分发给其他 Mac，需要 Apple Developer Program 的 **Developer ID Application** 证书
  （99 美元/年）并用 `xcrun notarytool` 公证；本地自签名无法替代。

## 文字国际化规范（通用）

默认语言是简体中文。面向用户的文案（界面、弹窗、日志、命令行帮助与报错）一律按下面规范处理，后续新增或修改工程都照此执行；`app-installer` 是原生应用的参照实现。

### 所有工程必须遵守

- **不硬编码用户可见文案**：所有文案从文案资源按 key 取，代码里只保留中文默认值，作为缺 key 或缺翻译时的回退。
- **默认中文**：缺 key 或缺某语言翻译时回退到简体中文，不能显示空白或 key 本身。
- **带变量的句子不拼接语序**：用位置参数（如 `%1$@`、`%2$d` 或各语言库的等价写法），交给格式化函数按当前语言组装。
- **逻辑判断不依赖翻译后的文本**：状态、错误类型用枚举或错误码判断，不能拿显示文案做比较。
- **技术标识符不翻译**：`app.json`、字段名、`--build` / `--list` 等命令行参数、`setup` / `ready`、`codesign`、Bundle ID、路径、代码里的 key 名。
- **日期、数字、文件大小、度量**：用系统或库的本地化格式化能力，不手拼单位。
- **布局留伸缩余量**：不写死文字宽度或高度，译文变长时允许控件伸展、换行或截断。
- **新增语言只加文案资源**，不改业务代码；增删改 key 时同步更新全部语言文件。

### 原生 macOS 应用（Swift / AppKit / SwiftUI）参照实现

参照 `app-installer/`（`Resources/` + `Sources/AppInstaller.swift` + `scripts/build.sh`）：

- 文案资源放在项目目录的 `Resources/<语言>.lproj/` 下（如 `zh-Hans.lproj`、`en.lproj`）：
  `Localizable.strings` 放界面/状态/报错/命令行文案，`InfoPlist.strings` 放应用显示名 `CFBundleDisplayName`。
- key 用小写点分、按模块加前缀（如 `window.title`、`button.buildAndInstall`、`error.noManifest`、`status.notBuilt`、`cli.usage.help`）；`.strings` 内按注释分组，`zh-Hans` 的值与代码里的中文默认值保持一致。
- 代码用统一的取文案函数，缺失时回退中文：

  ```swift
  func L(_ key: String, _ fallback: String) -> String {
      Bundle.main.localizedString(forKey: key, value: fallback, table: nil)
  }
  ```

  带位置参数的文案再用 `String(format:locale:arguments:)` 包一层（见 `AppInstaller.swift` 里的 `LF`）。
- 用 `swiftc` 直接构建、没有 Xcode 工程时，构建脚本必须把 `Resources/*.lproj` 拷进 `.app/Contents/Resources/`，拷贝前用 `plutil -lint` 校验每个 `.strings`（有 Xcode 工程时由 String Catalog 生成，同样要保证资源进入 `.app`）。
- Info.plist 必须声明 `CFBundleDevelopmentRegion = zh-Hans` 和 `CFBundleLocalizations`（列出全部语言）；`CFBundleDisplayName` 在 plist 里写中文默认值，其他语言由 `InfoPlist.strings` 覆盖。
- 改完文案要重新构建应用；`.app` 是构建产物，不直接手改里面的 `.strings`。

### 其他技术栈自选方式

满足上面的原则即可，实现方式按各自技术栈选，并在该项目的 `README.md` 里写明用的是哪一种：

| 类型 | 可选做法 |
|---|---|
| Python 桌面程序（tkinter / PyQt 等） | 按语言拆分的字典表，或 `gettext` + `.po` / `.mo` |
| Python 命令行工具 | `argparse` 帮助文本和输出走同一套字典 / `gettext` |
| Web / Electron | `i18next` 等库 + 按语言拆分的 JSON 文案文件 |
| 纯命令行小工具（无界面） | 可只输出中文，不强制多语言；报错格式和命令行参数名仍按“技术标识符不翻译”处理 |

### 自检

- 用中文、英文（或新增语言）各启动一次，确认界面、弹窗、日志、命令行输出都已切换；未翻译的语言（如系统语言是法语）应回退中文。
- 终端里可临时切换语言验证：

  ```bash
  ./AppInstaller.app/Contents/MacOS/AppInstaller -AppleLanguages '(en)' --help
  ./AppInstaller.app/Contents/MacOS/AppInstaller -AppleLanguages '(fr)' --help   # 未翻译语言回退中文
  ```

- `.strings` 过了 `plutil -lint` 且已打进 `.app/Contents/Resources/<语言>.lproj/`。

## 约定

- 面向用户的文案按上面的「文字国际化规范」处理。
- 每个子项目目录里放自己的 `README.md`、`requirements.txt`、启动脚本；要打包成 `.app` 的项目放一个 `app.json`，不再各写构建脚本。
- 项目专属内容（安装、用法、调参、权限细节、故障排查）写在各自 README，不写进根 README。
- 虚拟环境 `.venv/`、构建产物 `.app/`、下载的大模型文件不进 git（见各目录 `.gitignore`）；根目录的 `AppInstaller.app/` 和 `apps/` 也不进 git。
- 运行时数据和日志不放在仓库里：`~/Library/Application Support/<App>/` 和 `~/Library/Logs/`。
- 新增项目后在上面的「项目列表」里加一行。
