# EyeMouse — 用眼睛控制鼠标

用 MacBook 内置摄像头追踪虹膜位置，经过多点校准回归后，把视线映射成屏幕坐标并移动鼠标光标。
**只移动光标，不点击**（发点击事件需要「辅助功能」权限，本项目故意不用，装好即跑）。

- 旧版 9 点 `gaze_quad4` 校准的留一校准点中位误差约 57 pt；当前版本改为 5×4=20 点校准（最底一行落在 Dock 区域），
  候选模型加入正则化 RBF / 薄板样条（仍只使用眼球特征），并重做光标控制为
  「固定低通 + 限速缓动 + 自动靠近减速 + 小死区滞回」。新校准后的实际误差以 `EyeMouse.log` 为准。

---

## 怎么用（30 秒版）

在仓库根目录先构建安装器（生成 `AppInstaller.app`，只需一次），之后双击它选 `eye-mouse` 目录 → 点「构建并安装」：

```bash
# 在仓库根目录执行
./app-installer/scripts/build.sh
open AppInstaller.app
```

在安装器里点「选择目录…」选中 `eye-mouse` → 点「构建并安装」；完成后在应用列表里双击 `EyeMouse`（或点「打开」）启动。

也可以全用命令行（缺少 `.venv` 或模型时会自动先跑 `setup.sh`）：

```bash
# 在仓库根目录执行
./AppInstaller.app/Contents/MacOS/AppInstaller --build eye-mouse
open apps/EyeMouse.app          # 安装好的 App 在仓库根目录的 apps/ 里
```

也可以先在 `eye-mouse/` 里单独 `./scripts/setup.sh` 准备环境和模型，安装器检测到环境齐全就会跳过这一步。

1. 首次会弹「EyeMouse 想使用摄像头」→ 点 **允许**。
2. 屏幕变黑 → 按 **空格** 开始校准 → 依次盯住 **20 个白点（5 列 × 4 行）**，每个约 2 秒（全程约 45 秒；最下排点位于 Dock 图标区域）。
3. 右上角出现小面板 → 此时是**暂停**状态，点 **继续** 视线才接管光标；想改手感可点 **调参** 用滑块实时调。
4. 想停（急停，四条路任选）：
   - **键盘 `Esc` 或 `P`**（轮询硬件键状态，任意 App 在前台都有效，不需要权限，不拦截按键）
   - **动一下触控板/鼠标**（程序自动交出控制并保持暂停）
   - 把光标停在**左上角 12pt 急停区 0.6 秒**
   - 点面板「关闭摄像头」（或面板右上角红叉）结束程序并关闭摄像头；只想临时停光标用「暂停」

没有校准文件时启动会自动进入校准；之后启动直接读取上次的校准并保持暂停。
每次校准结束会根据你的噪声和眨眼幅度**自动算一套个人参数**写进 `calib.json`，不用手调。

### 安全保护（不会抢鼠标）

| 保护 | 行为 |
|---|---|
| **键盘急停** | 追踪中按 `Esc` 或 `P` → 立刻暂停并 `NSBeep()` 响一声，面板显示「已暂停（键盘急停）」。用 `CGEventSourceKeyState` 每帧轮询，只在上升沿触发，长按不会重复触发；不吞键（前台 App 也会收到这个按键）。暂停时完全不响应。键位由 `config.json` 的 `emergency_keys` 配置 |
| **手动优先** | 每次更新前对比光标实际位置和程序上次写入的位置；偏差 > 3pt 就认定你在手动移动（触控板/鼠标/其他程序），立刻暂停并显示「已暂停（手动接管）」。点「继续」才恢复 |
| **默认暂停** | 启动和校准完成后都不自动接管光标，必须手动点「继续」 |
| **左上角急停区** | 光标停在屏幕左上角 12×12pt 区域内持续 0.6 秒 → 暂停。可用 `emergency_corner: false` 关掉 |
| **无脸/眨眼即停** | 看不到脸或正在眨眼时不更新光标；脸离开 >0.4 秒重置平滑器 |

### 光标控制：固定平滑 + 自动靠近减速

控制流程（`cursor.py`）：

1. **3 帧中值**：按相机帧处理，单帧关键点毛刺直接压掉，不进入平滑器。
2. **固定低通**：截止频率约 `smooth_hz`（默认 2.0Hz），手感与速度无关，不会忽快忽慢。
3. **停稳滞回**：光标停住时记下停靠点；只有平滑后的目标持续偏离停靠点超过 `wake_radius`（默认 16pt）
   满 `confirm_time`（默认 0.13s）才唤醒光标。静止注视的微小漂移不会让光标一点点乱走。
4. **限速 + 自动靠近减速**：唤醒后速度 = `min(max_speed, 距离 / follow_tau)`：
   距离远 → 快速平滑滑过去（不会瞬移）；越靠近目标速度越慢，方便看着光标微调。
5. **小死区**：追到离目标 `deadzone`（默认 6pt）以内就停稳，并把当前位置记为新的停靠点。

不再使用旧版 69×98pt 的大锁定椭圆；大跨度移动被 `max_speed`（约 2600pt/s）限制在约 0.6–0.8 秒内滑过去。
眨眼判定：blendshape 分数超过个人阈值（默认 0.65，由校准期记录到的真实眨眼峰值自动定 0.60–0.80）
或眼睛张开度低于自适应基线的 38%（并低于绝对下限约 0.09）才算眨眼；向下看屏幕底部时眼睑收窄、
eyeBlink 分数自然升到 0.45–0.55，不会再把看 Dock 误判成眨眼。眨眼帧不更新光标，眨眼结束后再静默 `blink_hold`（0.18s）等眼睛重新聚焦。

---

## 原理

```
内置摄像头 1280×720 @30fps（OpenCV / AVFoundation）
  └─ MediaPipe Face Landmarker（478 个关键点，含虹膜 468–477、头部姿态矩阵、眨眼 blendshape）
       └─ 视线特征：每只眼用 5 个虹膜关键点的平均位置，在眼角连线坐标系中的归一化坐标（左右眼平均 + 交叉/二次项）
                    （只用眼球坐标，不用头姿/距离特征，避免实时头动把预测放大到屏幕外）
            └─ 20 点校准 → 候选模型（岭回归多项式 / 正则化 RBF / 薄板样条）按留一校准点误差自动选 → 屏幕坐标 (pt)
                 └─ 按人自动定参（残差噪声 → 平滑/跟随/限速/死区/唤醒；眨眼峰值 → 眨眼阈值）
                      └─ 3 帧中值 + 固定低通 + 停稳滞回 + 限速缓动 + 小死区
                           └─ CGWarpMouseCursorPosition 移动光标
```

为什么要这样做：

- **眼角连线归一化**：横向/纵向都用眼角连线做基准（旋转、缩放不变），比用上眼睑稳定得多（眼睑会跟着视线动）；左右眼平均和 5 点虹膜中心能压掉单点抖动。
- **只用眼球坐标**：实测把头部姿态/人脸距离（yaw/pitch/scale）放进回归会让光标漂移——实时头姿变 1° 就能把预测坐标放大几百 pt，直接把光标甩到屏幕顶部。因此候选模型只使用对头姿不敏感的眼角归一化虹膜坐标，并在预测时对超出校准范围过多的特征做限幅（±35% 校准范围），防止二次项/RBF 外推爆炸。
- **留一校准点交叉验证**：每个校准点都用「模型没见过的那个点」来测误差，在多项式特征集 × 正则强度、RBF × 正则强度、薄板样条 × 正则强度里自动选最好的那组。核模型用每个校准点的特征中位数作中心，避免几百帧样本拖慢/过拟合。
- **固定低通**：旧版 One-Euro 在快慢移动时截止频率变化，手感时延迟时灵敏；现在固定截止频率，速度只由限速和靠近减速控制。
- **停稳滞回与自动减速**：静止时靠 `wake_radius` + `confirm_time` 钉住光标；移动时靠近目标自动减速（`距离 / follow_tau`），停在 `deadzone` 内，兼顾防抖和微调。
- **无脸即停、眨眼帧过滤**：低头看键盘、眨眼瞬间都不更新光标；脸离开 >0.4 秒会重置平滑器，回来不拖影。

---

## 目录结构

```
eye-mouse/
├── .venv/                        # python3.13 虚拟环境（git 忽略）
├── models/face_landmarker.task   # MediaPipe 模型，setup.sh 下载（git 忽略）
├── app.json                      # 打包声明（名称/Bundle ID/入口/相机权限说明），根目录 AppInstaller 读取
├── eye_mouse/
│   ├── landmarks.py              # 关键点索引 → 视线特征（5 点虹膜中心 + 眨眼判定）
│   ├── model.py                  # 特征向量、岭回归、核回归(RBF/TPS)、留一评估、离群清洗、个人参数推导、读写 calib.json
│   ├── tracker.py                # 相机权限请求 + 采集 + FaceLandmarker 推理 + 眨眼峰值记录（后台线程）
│   ├── cursor.py                 # 屏幕几何、光标移动、3 帧中值、固定低通、滞回、限速缓动
│   ├── ui.py                     # 全屏 20 点校准窗口、置顶控制面板、调参滑块窗口（AppKit）、校准前备份
│   ├── main.py                   # 启动入口、主循环、按钮/键盘急停、个人参数/界面调参即时应用
│   ├── refit.py                  # 离线重拟合/诊断：用 last_calibration.json 评估模型并更新 calib.json
│   └── smoke.py                  # 冒烟测试：只看相机/关键点，不动光标
├── scripts/setup.sh              # 一键装环境（Python/venv/依赖/模型）
├── run.command                   # 在终端里跑（方便看输出）
├── requirements.txt
└── README.md
```

---

## 安装（手动步骤）

`scripts/setup.sh` 做的就是下面这些（只准备环境，不再打包）：

```bash
brew install python@3.13
/opt/homebrew/opt/python@3.13/bin/python3.13 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
curl -sSL -o models/face_landmarker.task \
  https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task
```

打包和安装由根目录 `app-installer/` 统一完成，在 `eye-mouse/app.json` 里声明了 `NSCameraUsageDescription`，
生成到 `apps/EyeMouse.app` 并 ad-hoc 签名：

```bash
# 在仓库根目录
./app-installer/scripts/build.sh     # 生成 AppInstaller.app（只需一次）
open AppInstaller.app                # 选 eye-mouse → 构建并安装
# 或命令行：
./AppInstaller.app/Contents/MacOS/AppInstaller --build eye-mouse
```

模型 SHA-256：`64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff`

依赖：`mediapipe 1.5.0`（带 `opencv-contrib-python`、`numpy`、`matplotlib`）、
`pyobjc-framework-Quartz / Cocoa / AVFoundation 13.1`。

---

## 权限说明

| 权限 | 是否需要 | 说明 |
|---|---|---|
| 摄像头 | **需要** | 首次启动弹窗，授予 `apps/EyeMouse.app`。OpenCV 自己请求权限时不等待结果，所以代码先用 AVFoundation 显式请求并等用户点「允许」 |
| 辅助功能 | **不需要** | `CGWarpMouseCursorPosition` 实测在未授权时也能移动光标（`AXIsProcessTrusted()==false` 仍成功） |

为什么必须用 `apps/EyeMouse.app` 启动：macOS 要求访问摄像头的进程所在 App 的 `Info.plist` 里有
`NSCameraUsageDescription`。OpenCode.app / Terminal.app 没有这个字段，直接在里面跑会被拒绝或崩溃。
`apps/EyeMouse.app` 就是这个壳：由根目录的 AppInstaller 按 `app.json` 生成，`Contents/MacOS/EyeMouse`
是个 shell 脚本，用绝对路径 `exec` 到本目录 `.venv` 的 Python。

Bundle ID：`com.caojun.eyemouse`。权限被拒后重新弹窗：

```bash
tccutil reset Camera com.caojun.eyemouse
open apps/EyeMouse.app

# 需要连同其它权限一起重置时：
tccutil reset All com.caojun.eyemouse
```

注意 `.app` 里记录的是到本目录的绝对路径，**不要把 EyeMouse.app 单独拷走**（拷走仍会去仓库里找 `.venv`）；
如果移动了仓库位置，用根目录 AppInstaller 重新构建安装一次即可。重新构建前安装器会先结束正在运行的 EyeMouse，
再整体替换 `apps/EyeMouse.app`。每次重新构建后 ad-hoc 签名会变化，macOS 可能重新询问摄像头权限。

---

## 使用细节

### 校准

- 按空格后 3 秒倒计时，然后 **5×4 共 20 个白点**，每个点：静置 0.70s → 采集 1.20s → 间隔 0.20s（全程约 45 秒）。
- 横坐标在 10%/30%/50%/70%/90%；纵坐标在 10%/38%/66%/95%，最顶一行靠近菜单栏、最底一行直接落在底部 Dock 图标区域，保证屏幕上下边缘都能映射到。
- 采集期间每帧特征都会收下，眨眼帧/没脸的帧自动丢弃，且眨眼或丢脸后会再忽略 0.22s 避开睁眼恢复帧；某点样本数不足 8 帧时会自动延长采集，最多再等 1.5 秒。
- 结束后先做逐点聚类清洗：去掉与稳态注视簇距离过远的走神/眨眼恢复/眼动过渡帧，再按特征离群值二次剔除。
- 结束时逐点检查：**20 个点任一点不足 8 帧就中止本次校准并保留旧校准**，面板和日志会指出缺样本的点，不会写出缺半屏的模型。
- 重新校准前会把旧的 `calib.json` 和 `last_calibration.json` 各备份为 `*.bak`；采样不够或拟合失败不会丢掉可用校准。
- 结束后：按点剔除离群帧 → 在多项式特征集 + 正则化 RBF / 薄板样条候选里按留一误差选最优 → 根据残差推导个人参数 → 写入 `~/Library/Application Support/EyeMouse/calib.json`。模型里同时记录留一误差与各点误差（`quality` 块），供面板调参窗口只读显示。
- 未清洗的原始样本 + 元数据（屏幕尺寸、20 个校准点坐标、眨眼峰值）同时存到 `~/Library/Application Support/EyeMouse/last_calibration.json`，之后可用 `refit.py` 离线重算，不用重新校准。
- 结束后在日志打印每个点的特征中位数、各点留一误差和算出的个人参数。
- 面板显示 `误差 ±xx pt · 平滑 xxHz · 死区 xxpt`，并给出提示：<180 好；180–300 偏粗；>300 建议重新校准。
- 中途按 **Esc** 取消。

### 按人自动定参

不同人的眼型、视轴、坐姿距离、眨眼幅度、手/眼噪声都不一样，所以参数分三层：

**优先级：内置默认 < `calib.json` 的 `personal` 块（version ≥ 5） < `config.json` 里显式写成非默认值的键**

旧版 `calib.json` 里的旧个人参数块（`version < 5`，包括旧版 4 的 0.488 眨眼阈值，以及更早的 `lock_rx / min_cutoff / beta`）会被忽略，使用默认参数直到重新校准。
旧 `config.json` 里已废弃的键（`min_cutoff / beta / lock_*` 等）也会被忽略并在日志提示。
要完全关掉自动定参：在 `config.json` 里设 `"auto_personal": false`。

校准结束时用拟合好的模型对每个样本预测，算稳健残差标准差 `σx、σy`（`median(|残差|)×1.4826`，pt），
令 `σavg = (σx+σy)/2`，然后推导：

| 个人参数 | 公式 |
|---|---|
| `smooth_hz` | `clamp(2.2 × 25 / max(25, σavg), 1.8, 2.7)` Hz，噪声越大平滑越强 |
| `follow_tau` | `clamp(0.10 × σavg / 25, 0.09, 0.17)` s，噪声越大跟随越慢越稳 |
| `max_speed` | `clamp(2600 + 20 × (σavg − 25), 2400, 3200)` pt/s |
| `deadzone` | `clamp(0.22 × σavg, 4.5, 8.0)` pt |
| `wake_radius` | `clamp(max(deadzone × 2.2, 0.55 × σavg), 12, 22)` pt |
| `confirm_time` | `clamp(0.12 × σavg / 25, 0.10, 0.18)` s |
| `blink_threshold` | `clamp(median(校准期真实眨眼峰值) × 0.85, 0.60, 0.80)`；不足 2 次眨眼用 0.65。只记录 blendshape 分数 ≥0.60 或真正闭眼的峰值，避免向下看拉低阈值 |

- 个人参数随 `calib.json` 保存；换人、换坐姿、戴/摘眼镜后请点「重新校准」。
- 旧版按屏幕比例存的 `lock_rx_frac` 等已不再使用；当前控制参数是 pt 单位，换屏后建议重新校准。
- 想手动微调某个参数：点面板「调参」用滑块改（立即生效并写回 `config.json`），或直接在 `config.json` 里写非默认值（重启后生效）。

### 面板（右上角置顶）

| 按钮 | 作用 |
|---|---|
| 暂停 / 继续 | 停止/恢复光标跟随（暂停时不动光标，但摄像头仍保持跟踪） |
| 调参 | 打开调参小窗口；若追踪中会先暂停，调完关掉窗口点「继续」 |
| 重新校准 | 重新走一遍 20 点校准（会先备份旧校准） |
| 关闭摄像头 | 停止相机采集、结束进程并释放摄像头（面板右上角红叉同样会完整退出） |

面板是普通窗口，用触控板/鼠标点就行，不需要权限。面板有焦点时按 `Esc` / `P` 同样触发键盘急停。状态行会显示：追踪中 / 没有检测到脸 / 眨眼，暂停移动 / 已暂停 / 已暂停（手动接管） / 已暂停（急停） / 已暂停（键盘急停） / 校准中。隐藏或最小化后点 Dock 图标可重新显示面板；调参窗口的红叉只收起调参窗口，不退出程序。

### 界面调参（面板「调参」）

点面板「调参」打开独立小窗口：

- 顶部只读显示当前校准模型（线性/核、特征集、lam）、留一误差、样本数/点数、噪声 σx/σy、眨眼记录数，以及当前手动覆盖了哪些键。
- 8 个滑块实时调整：`smooth_hz`、`follow_tau`、`max_speed`、`deadzone`、`wake_radius`、`confirm_time`、`blink_threshold`、`blink_hold`。拖动后立即应用到正在运行的光标控制和眨眼判定，并写回 `config.json`；滑块数值等于默认值时不算覆盖，非默认值才作为手动覆盖优先于个人参数。
- 「恢复个人参数」按钮清除这 8 项的手动覆盖，回到 `calib.json` 的 personal 值（或默认值），并重写 `config.json`。
- 「关闭」只收起窗口，程序保持暂停；要恢复视线控制请点面板「继续」。重新校准开始时调参窗口会自动收起。
- 调参窗口关闭不会退出程序，摄像头仍工作；要彻底关闭摄像头请点主面板的「关闭摄像头」或直接点主面板红叉。

### 调参（config.json）

配置在 `~/Library/Application Support/EyeMouse/config.json`（首次启动自动生成），改完重启 App：

| 键 | 默认 | 含义 |
|---|---|---|
| `smooth_hz` | 2.0 | 固定低通截止频率（Hz）。调小更稳更不抖但延迟更大；调大更跟手但更易抖。默认会被个人参数覆盖 |
| `follow_tau` | 0.11 | 跟随时间常数（秒）。贴近目标时速度≈距离/τ，越大靠近越慢越稳；调小追得更急 |
| `max_speed` | 2600 | 光标最大移动速度（pt/s）。调小大跨度移动更舒缓，调大更快 |
| `deadzone` | 6.0 | 死区（pt）。追到离目标这么近就停稳。调小更准但更易抖 |
| `wake_radius` | 16.0 | 停稳滞回半径（pt）。停住后目标要偏离停靠点超过它才唤醒光标；调大更抗静止漂移但小幅微调更费力 |
| `confirm_time` | 0.13 | 目标偏离 `wake_radius` 需持续多久才唤醒（秒）。调大更稳但启动移动更慢 |
| `margin` | 0.0 | 离屏幕边缘的留白（pt） |
| `camera` | 0 | 摄像头序号（一般不用改） |
| `width` / `height` | 1280 / 720 | 采集分辨率。降为 640×480 更快但虹膜更糊 |
| `blink_hold` | 0.18 | 眨眼结束后再静默多久（秒） |
| `blink_threshold` | 0.65（由个人参数算出） | blendshape 眨眼阈值；显式非默认值会覆盖个人阈值 |
| `manual_override_tol` | 3.0 | 手动接管判定阈值（pt）：光标偏离程序写入位置超过它就自动暂停 |
| `emergency_corner` | true | 是否启用左上角急停区 |
| `emergency_corner_size` | 12 | 急停区边长（pt） |
| `emergency_corner_dwell` | 0.6 | 光标要在急停区待多久才触发（秒） |
| `emergency_keys` | `["esc","p"]` | 键盘急停键。可用键名：`esc`、`p`、`space`、`return`、`tab`、`f8`、`f9`、`f10` |
| `auto_personal` | true | 是否使用 `calib.json` 里的个人参数（false = 忽略 personal 块，全部用默认/手动值） |
| `debug_log` | false | true = 追踪时每秒把实时特征 `gx/gy`、原始/平滑坐标、光标位置、状态(hold/follow)写进日志（排查用，正式使用建议关掉） |

调参方向参考：光标**静止乱晃** → 调大 `wake_radius` / `confirm_time` 或调小 `smooth_hz`；光标**刚开始动太迟钝** → 调小 `confirm_time` 或 `wake_radius`；**大范围移动太慢** → 调大 `max_speed`；**靠近目标停不住/过冲** → 调大 `follow_tau` 或 `deadzone`；**落点太粗** → 调小 `deadzone`（4–5pt）。注意：在 `config.json` 里显式写出非默认值就会覆盖个人参数；想保留自动定参就别动这些键。

### 数据文件

| 路径 | 内容 |
|---|---|
| `~/Library/Application Support/EyeMouse/calib.json` | 校准模型（自动选出的模型与参数）+ `personal` 个人参数块（version 5） |
| `~/Library/Application Support/EyeMouse/calib.json.bak` | 每次重新校准 / `refit --apply` 前的上一份校准 |
| `~/Library/Application Support/EyeMouse/last_calibration.json` | 上次校准的未清洗样本 + 屏幕尺寸/校准点/眨眼峰值元数据（供 `refit.py` 离线重算） |
| `~/Library/Application Support/EyeMouse/last_calibration.json.bak` | 上一次的原始样本备份 |
| `~/Library/Application Support/EyeMouse/config.json` | 调参配置 |
| `~/Library/Logs/EyeMouse.log` | 运行日志（含每次校准的逐点误差、个人参数、急停记录、可选实时调试） |

删除 `calib.json` 后再启动会自动进入校准。

---

## 精度与限制

- **旧版 9 点 `gaze_quad4` 参考**：训练残差中位约 32 pt，留一校准点中位误差约 57 pt（角点是外推所以偏大）。20 点 + 核模型候选后以新校准日志的留一误差为准，预期会改善区域级落点精度。
- **垂直比水平差**：摄像头在屏幕顶部，俯仰方向眼球转动对应的图像位移被压缩，垂直误差通常是水平的 1.5–2 倍。
- **对光线敏感**：正面、均匀的光最好；背光（窗户在身后）或屏幕反光会让虹膜关键点漂移。
- **眼镜**：大部分情况可用，但镜片反光、镜框遮挡会明显增大误差。
- **头部要基本不动**：模型已不依赖头姿/距离特征，但大幅转头、换坐姿或换人后眼球特征的分布仍会变，建议点「重新校准」。
- **距离**：40–60cm 最合适，太远虹膜在画面里太小。
- **延迟**：相机 30fps + 推理约 15–25ms + 固定低通 + 唤醒确认，从视线移动到位到光标停稳约 0.6–0.9s（大跨度）或 0.2–0.4s（小范围）；这是换取手感和稳定性的代价，可用 `follow_tau` / `smooth_hz` / `confirm_time` 微调。
- **没有点击功能**：需要的话下一步可以加「注视停留触发单击」（要授予辅助功能权限），或配合系统的「停留控制」。
- 系统自带的「辅助功能 → 指针控制 → 头部指针」跟的是头而不是眼睛，更稳但需要动头；本项目只动眼睛。
