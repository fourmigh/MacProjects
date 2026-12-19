"""本地 / 云端模型能力档位（人工粗分类，供下拉框标记与筛选使用）。

档位只做三档，用于判断「和本地模型比，云端模型是相近、明显更强、还是明显更弱」：
- 1 轻量档：约 7B–9B 或小参数 Flash 级别
- 2 中档：约 20B–40B / 本地可跑量级
- 3 旗舰档：云端大参数模型，明显强于本机可跑的本地模型

分类依据是模型定位、参数规模与公开跑分，仅供对比前粗筛；新模型/定位不明确的模型
不列入下表，界面不做标记（无法判断）。维护时直接改本文件的字典即可。
"""
from __future__ import annotations

LEVEL_SMALL = 1
LEVEL_MID = 2
LEVEL_FLAGSHIP = 3

TIER_LABELS = {
    LEVEL_SMALL: "轻量档",
    LEVEL_MID: "中档",
    LEVEL_FLAGSHIP: "旗舰档",
}

# 本地 Ollama 模型名 -> 档位
LOCAL_TIERS: dict[str, int] = {
    "qwen3.8:27b-mlx": LEVEL_MID,   # 27B 密集，中档
    "ornith-1.5:9b": LEVEL_SMALL,  # 9B，轻量档
}

# 云端模型 model_id（不含 provider 前缀，free 版本单独列出）-> 档位
CLOUD_TIERS: dict[str, int] = {
    # 轻量档
    "mimo-v2.6-flash": LEVEL_SMALL,
    "mimo-v2.6-flash-free": LEVEL_SMALL,
    # 中档（本地可跑量级 / Flash 档）
    "qwen3.8-flash": LEVEL_MID,
    "glm-5.3-flash": LEVEL_MID,
    "hy4-flash": LEVEL_MID,
    "hy4-flash-free": LEVEL_MID,
    "flint-v1.1-free": LEVEL_MID,
    "nemotron-3.5-lightning-free": LEVEL_MID,
    "muse-ember-1.1": LEVEL_MID,
    "muse-ember-1.1-free": LEVEL_MID,
    # 旗舰档（云端大模型，明显强于本地 27B 级）
    "deepseek-v4-pro": LEVEL_FLAGSHIP,
    "deepseek-v4.1-flash": LEVEL_FLAGSHIP,
    "deepseek-v4.1-flash-fast": LEVEL_FLAGSHIP,
    "deepseek-v4.1-flash-free": LEVEL_FLAGSHIP,
    "glm-5.3": LEVEL_FLAGSHIP,
    "glm-5.4": LEVEL_FLAGSHIP,
    "kimi-k3": LEVEL_FLAGSHIP,
    "kimi-k3.1-pro": LEVEL_FLAGSHIP,
    "gpt-5.6-luna": LEVEL_FLAGSHIP,
    "gpt-6-luna": LEVEL_FLAGSHIP,
    "gemini-4-argon": LEVEL_FLAGSHIP,
    "grok-4.7": LEVEL_FLAGSHIP,
    "claude-haiku-5-5": LEVEL_FLAGSHIP,
    "minimax-m3": LEVEL_FLAGSHIP,
    "minimax-m3.1-flash": LEVEL_FLAGSHIP,
    "minimax-m4": LEVEL_FLAGSHIP,
    "qwen3.7-plus": LEVEL_FLAGSHIP,
    "qwen3.8-max": LEVEL_FLAGSHIP,
    "qwen4-max": LEVEL_FLAGSHIP,
    "step-5": LEVEL_FLAGSHIP,
    "hy4": LEVEL_FLAGSHIP,
    "beam-contributor": LEVEL_FLAGSHIP,
    "longcat-2.5": LEVEL_FLAGSHIP,
    "mimo-v2.6-pro": LEVEL_FLAGSHIP,
    "nemotron-3.5-super-vl-free": LEVEL_FLAGSHIP,
}

# 相对本地模型的能力关系 -> 下拉项前缀
# 四种前缀长度一致（符号 + 空格 + 两个汉字 + “ · ”），保证列表对齐
# 四个开头都用居中图标（★ ↑ ↓ ◇），在 PingFang SC 下等宽且视觉居中；
# 不用 "?"（半角偏窄）或 "？"（全角但字形偏左，视觉上不居中）
MARKERS: dict[str, str] = {
    "peer": "★ 相近 · ",
    "stronger": "↑ 更强 · ",
    "weaker": "↓ 更弱 · ",
    "unknown": "◇ 未知 · ",
}


def tier_label(tier: int | None) -> str:
    if tier is None:
        return "未分类"
    return TIER_LABELS.get(tier, "未分类")


def compare_to_local(local_name: str, cloud_model_id: str) -> tuple[str, int | None, int | None]:
    """返回 (关系, 本地档位, 云端档位)。

    关系取值为 "peer" / "stronger" / "weaker" / "unknown"。
    任一侧未分类时返回 "unknown"（下拉项前缀显示为 “◇ 未知 · ”）。
    """
    local_tier = LOCAL_TIERS.get(local_name)
    cloud_tier = CLOUD_TIERS.get(cloud_model_id)
    if local_tier is None or cloud_tier is None:
        return "unknown", local_tier, cloud_tier
    if cloud_tier == local_tier:
        return "peer", local_tier, cloud_tier
    if cloud_tier > local_tier:
        return "stronger", local_tier, cloud_tier
    return "weaker", local_tier, cloud_tier
