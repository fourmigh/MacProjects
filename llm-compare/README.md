# LLM Compare — Ollama 本地 × OpenCode 云端并排对比

输入一段话，同时发给 **Ollama 本地模型** 和 **OpenCode 里的云端模型**，左右并排显示两边的回复，并在中间栏实时展示耗时、速度和 token 数据。

## 界面

```
┌──────────────────────────────────────────────────────────────┐
│ 多行输入框（⌘↩ 发送）                      [发送] [停止] [刷新]│
├──────────────────┬───────────────────────┬───────────────────┤
│ Ollama 本地  ▼   │ 思考档位（共用） ▼     │ OpenCode 云端  ▼  │
│                  │ 档位映射：…            │                   │
│                  │ 本地：状态 / 计时      │                   │
│                  │ 云端：状态 / 计时      │                   │
│ 本地回复（流式） │ 指标表格（本地/云端）  │ 云端回复          │
│                  │ 结论：谁更快…          │ （非流式，返回后  │
│                  │ 提示文字               │   整段显示）       │
└──────────────────┴───────────────────────┴───────────────────┘
```

- **左侧下拉框**：Ollama 本地可对话模型（自动过滤 embedding 模型）。
- **右侧下拉框**：OpenCode 云端对话模型（`opencode-go/*`、`opencode/*` 等，来自 OpenCode 本地服务 `/api/model`）。
- **中间「思考档位（共用）」**：只用一个下拉框控制两边的思考强度，保证同等条件下的对比：
  - `默认（不传）`：两边都不传档位参数，由各自模型/服务端使用默认值。
  - `低 / 中 / 高`：按各模型自身支持的档位**就近映射**，下方“档位映射”会显示实际参数。例如 `中`：
    - Ollama `qwen3.8:27b-mlx`（支持 `false/low/medium/xhigh`）→ `think=medium`
    - OpenCode `deepseek-v4.1-flash-fast`（支持 `low/high/max`）→ `variant=high`
    - Ollama `ornith-1.5:9b`（只有思考开/关）→ `think=true`
- **⌘↩ / Ctrl+↩** 发送；生成过程中可点「停止」。
- **中间栏蓝色提示面板下方的独立录像卡片「● 开始录像」**（与蓝色面板分开的两个控件）：把 LLMCompare 窗口画面录成 MP4（15 fps，H.264）。录制中按钮变为「■ 停止录像 00:12」，再点一次停止并保存；保存到 `~/Movies/LLMCompare/LLMCompare_YYYYMMDD-HHMMSS.mp4`，停止后弹窗显示完整路径并可「在访达中显示」。只录本软件窗口（展开中的下拉列表会合成进画面，鼠标位置画成半透明红点），**不录系统桌面，不需要屏幕录制权限**；关闭窗口时若正在录制会自动停止并保存。

### 能力匹配标记（云端下拉框）

选定一个本地模型后，云端下拉框会以它为基准，在每个云端模型前加标记（来源：`llm_compare/capability.py` 的人工档位表）：

| 标记 | 含义 | 排序 |
|---|---|---|
| `★ 相近 · ` | 与本地模型同档，能力相近 | 置顶 |
| `↑ 更强 · ` | 云端比本地高一档，明显更强 | 原顺序 |
| `↓ 更弱 · ` | 云端比本地低一档，明显更弱 | 原顺序 |
| `◇ 未知 · ` | 未分类（新模型/定位不明确），无法判断 | 原顺序 |

四种前缀的开头都是居中图标（`★ ↑ ↓ ◇`），在 PingFang SC 下等宽，前缀总宽度一致，模型名称在列表里左对齐。

档位分三档：轻量档（约 7B–9B）、中档（约 20B–40B / 本地可跑量级）、旗舰档（云端大参数模型）。切换本地模型时前缀和排序实时刷新，当前选中的云端模型保持不变。中间栏的「能力匹配」行同步显示结论；差距较大时提示“对比差距较大”。档位是人工粗分类（依据参数量、模型定位与公开跑分），只用于对比前筛选，不是精确的跑分等价；维护时直接改 `capability.py` 里的 `LOCAL_TIERS` / `CLOUD_TIERS`。

当前档位表：

| 档位 | 本地模型 | 云端 model_id |
|---|---|---|
| 轻量档 | `ornith-1.5:9b` | `mimo-v2.6-flash`、`mimo-v2.6-flash-free` |
| 中档 | `qwen3.8:27b-mlx` | `qwen3.8-flash`、`glm-5.3-flash`、`hy4-flash`、`hy4-flash-free`、`flint-v1.1-free`、`nemotron-3.5-lightning-free`、`muse-ember-1.1`、`muse-ember-1.1-free` |
| 旗舰档 | — | DeepSeek V4.1 Flash 系列 / V4 Pro、GLM-5.3 / 5.4、Kimi K3 / K3.1 Pro、GPT-5.6 / 6 Luna、Gemini 4 Argon、Grok 4.7、Claude Haiku 5.5、MiniMax M3 / M3.1 Flash / M4、Qwen3.7 Plus / Qwen3.8 Max / Qwen4 Max、Step 5、Hy4、Beam Contributor、LongCat-2.5、MiMo-V2.6-Pro、Nemotron 3.5 Super VL Free |
| 未分类 | — | `big-pickle`、`iceman-free`、`iceman-contributor-free` 等 |

## 指标说明

| 指标 | 本地（Ollama） | 云端（OpenCode） |
|---|---|---|
| 总耗时 | 从同一开始时刻到最后一个数据块到达（墙钟） | 从同一开始时刻到 HTTP 响应完整返回（墙钟） |
| 首 token | 第一个 thinking 或正文分片到达 | —（非流式接口不返回） |
| 正文首字 | 第一个正文分片到达（开启思考时会大于首 token） | — |
| 速度 | `eval_count / eval_duration`（仅生成阶段） | 输出字数 / 总耗时（包含等待时间） |
| 输出 | `tokens`（括号提示里另有思考字数） | 字数 |
| 输入 tokens | `prompt_eval_count` | — |
| 加载耗时 | `load_duration`（模型未常驻时的冷启动加载） | — |

结论行按两边总耗时（同一开始时刻）比较，给出快多少秒、约几倍。

## 实现

- 技术栈：Python 3.13 + PySide6-Essentials（Qt），后台线程 + Qt Signal 更新界面。
- `llm_compare/providers.py`：Ollama 与 OpenCode 的 HTTP 客户端（只依赖标准库）。
  - Ollama：`GET /api/tags`、`POST /api/show`（读取 `capabilities` 与 `thinking.values/default`）、`POST /api/chat`（`stream:true`，可选 `think`）。
  - OpenCode：读取 `~/.local/state/opencode/service.json` 的地址与密码（HTTP Basic，用户名 `opencode`），`GET /api/model`、`GET /api/model/default`、`POST /api/experimental/generate/text`（非流式，可选 `model.variant`）。
- `llm_compare/capability.py`：本地/云端模型能力档位表与相对关系判断（相近/更强/更弱/未分类）。
- `llm_compare/recorder.py`：窗口录像（`QWidget.grab()` 抓帧 + 合成展开的下拉列表与鼠标红点 + PyObjC AVFoundation `AVAssetWriter` 编码 H.264 MP4）。
- `llm_compare/ui.py`：界面、档位映射、能力标记与置顶排序、计时与对比、录像按钮逻辑。
- `llm_compare/main.py`：入口。

## 安装与运行

```bash
# 1. 准备环境（Python 3.13 + .venv + PySide6-Essentials）
./scripts/setup.sh

# 2. 用根目录 AppInstaller 构建并安装到 apps/
../AppInstaller.app/Contents/MacOS/AppInstaller --build llm-compare
open ../apps/LLMCompare.app

# 也可以在终端直接跑（方便看日志）
./run.command
```

前置条件：

- Ollama 正在运行（`http://127.0.0.1:11434`），且已 `ollama pull` 至少一个对话模型。
- OpenCode 正在运行（本地服务默认 `127.0.0.1:49374`，凭据在 `~/.local/state/opencode/service.json`），并已连接可用的云端模型账号。

## 排错

- **左侧显示「Ollama 不可用」**：确认 Ollama 已启动；`curl http://127.0.0.1:11434/api/tags` 是否正常；点「刷新模型」重试。
- **右侧显示「OpenCode 不可用」**：确认 OpenCode 正在运行；检查 `~/.local/state/opencode/service.json` 是否存在且包含 `url`、`password`；点「刷新模型」重试。
- **云端回复显示限流/额度错误**：`opencode/*-free` 等免费模型可能触发 429（免费额度限制），换付费档模型或稍后再试。
- **云端偶发 404 / 502 / 503 / 504**：OpenCode 服务刚启动、模型目录还没加载完时可能出现；App 会对这几类瞬时错误自动重试 3 次（间隔 0.6s/1.2s）。若重试后仍失败，点「刷新模型」确认模型列表已更新，再重新发送。
- **本地回复有很长的等待才出正文**：模型在思考。把共用档位调到「低」或「默认」，或关闭思考（换用无思考模型）可加快；中间栏会显示「思考中（N 字）」。
- **Bundled App 里模型列表为空**：确认是在桌面会话里运行，且 OpenCode 的 service 文件在 `$HOME` 下可读。
