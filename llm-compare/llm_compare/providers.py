"""Ollama 与 OpenCode 本地服务的 HTTP 客户端。

只依赖 Python 标准库；流式/并发由上层（ui.py 的后台线程）负责。
"""
from __future__ import annotations

import base64
import http.client
import json
import os
import socket
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterator, Optional


class ProviderError(Exception):
    """带用户可读中文信息的调用错误；status 为 HTTP 状态码（连接失败为 0）。"""

    def __init__(self, message: str, status: Optional[int] = None) -> None:
        super().__init__(message)
        self.status = status


@dataclass
class OllamaModel:
    name: str
    supports_thinking: bool = False
    thinking_values: Optional[list[Any]] = None
    thinking_default: Any = None


@dataclass
class CloudModel:
    provider_id: str
    model_id: str
    name: str
    variants: list[str] = field(default_factory=list)

    @property
    def ref(self) -> str:
        return f"{self.provider_id}/{self.model_id}"

    @property
    def label(self) -> str:
        return f"{self.name}（{self.ref}）"


# --------------------------------------------------------------------------
# Ollama
# --------------------------------------------------------------------------

def ollama_base_url() -> str:
    host = os.environ.get("OLLAMA_HOST", "http://127.0.0.1:11434").strip()
    if not host:
        host = "http://127.0.0.1:11434"
    if not host.startswith(("http://", "https://")):
        host = "http://" + host
    return host.rstrip("/")


def _json_request(
    url: str,
    *,
    method: str = "GET",
    payload: Optional[dict] = None,
    headers: Optional[dict[str, str]] = None,
    timeout: float = 10.0,
) -> tuple[int, bytes]:
    data = None
    hdrs = dict(headers or {})
    if payload is not None:
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        hdrs["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=hdrs, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read()
    except urllib.error.URLError as exc:
        raise ProviderError(f"无法连接 {url}：{exc.reason}") from exc
    except (socket.timeout, TimeoutError) as exc:
        raise ProviderError(f"请求超时：{url}") from exc


def _extract_error_message(body: bytes) -> str:
    text = body.decode("utf-8", "replace").strip()
    try:
        obj = json.loads(text)
    except ValueError:
        return text[:400] or "未知错误"
    if isinstance(obj, dict):
        for key in ("message", "error", "detail", "reason"):
            val = obj.get(key)
            if isinstance(val, str) and val.strip():
                return val.strip()
    return text[:400]


def _show_ollama_model(name: str, timeout: float = 5.0) -> Optional[OllamaModel]:
    try:
        status, body = _json_request(
            f"{ollama_base_url()}/api/show",
            method="POST",
            payload={"model": name},
            timeout=timeout,
        )
    except ProviderError:
        return None
    if status != 200:
        return None
    try:
        info = json.loads(body.decode("utf-8", "replace"))
    except ValueError:
        return None
    caps = info.get("capabilities") or []
    if "completion" not in caps:
        return None
    thinking = info.get("thinking")
    values = None
    default = None
    if isinstance(thinking, dict):
        raw_values = thinking.get("values")
        if isinstance(raw_values, list) and raw_values:
            values = list(raw_values)
        default = thinking.get("default")
    return OllamaModel(
        name=name,
        supports_thinking="thinking" in caps,
        thinking_values=values,
        thinking_default=default,
    )


def list_ollama_models(timeout: float = 5.0) -> list[OllamaModel]:
    """列出 Ollama 里可对话（completion）的模型，并读取各自支持的思考档位。"""
    url = f"{ollama_base_url()}/api/tags"
    try:
        status, body = _json_request(url, timeout=timeout)
    except ProviderError as exc:
        raise ProviderError(
            f"Ollama 未运行或无法访问（{ollama_base_url()}）：{exc}"
        ) from exc
    if status != 200:
        raise ProviderError(f"Ollama 返回 HTTP {status}：{_extract_error_message(body)}")
    try:
        data = json.loads(body.decode("utf-8", "replace"))
    except ValueError as exc:
        raise ProviderError("Ollama /api/tags 返回了无法解析的内容") from exc
    names = [m.get("name") for m in data.get("models") or [] if m.get("name")]
    if not names:
        return []
    with ThreadPoolExecutor(max_workers=min(4, len(names))) as pool:
        results = list(pool.map(_show_ollama_model, names))
    return [m for m in results if m is not None]


def ollama_chat_stream(
    model: str,
    prompt: str,
    think: Any = None,
    timeout: float = 900.0,
) -> Iterator[tuple[str, Any]]:
    """流式调用 Ollama /api/chat。

    产出 ("thinking", 文本块) / ("content", 文本块) / ("done", 最终统计字典)。
    think 为 None 时不传该字段（使用模型默认档）。
    """
    parsed = urllib.parse.urlparse(ollama_base_url())
    host = parsed.hostname or "127.0.0.1"
    port = parsed.port or (443 if parsed.scheme == "https" else 80)
    path_prefix = parsed.path.rstrip("/")
    payload: dict[str, Any] = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "stream": True,
    }
    if think is not None:
        payload["think"] = think

    conn = http.client.HTTPConnection(host, port, timeout=timeout)
    try:
        conn.request(
            "POST",
            f"{path_prefix}/api/chat",
            body=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        resp = conn.getresponse()
        if resp.status != 200:
            body = resp.read()
            raise ProviderError(
                f"Ollama 请求失败（HTTP {resp.status}）：{_extract_error_message(body)}"
            )
        while True:
            line = resp.readline()
            if not line:
                break
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line.decode("utf-8", "replace"))
            except ValueError:
                continue
            if "error" in obj:
                raise ProviderError(f"Ollama 错误：{obj['error']}")
            msg = obj.get("message") or {}
            thinking = msg.get("thinking")
            if thinking:
                yield ("thinking", thinking)
            content = msg.get("content")
            if content:
                yield ("content", content)
            if obj.get("done"):
                yield ("done", obj)
                break
    except ProviderError:
        raise
    except (socket.timeout, TimeoutError) as exc:
        raise ProviderError("Ollama 响应超时") from exc
    except (OSError, http.client.HTTPException) as exc:
        raise ProviderError(
            f"无法连接 Ollama（{ollama_base_url()}）：{exc}。请确认 Ollama 正在运行。"
        ) from exc
    finally:
        conn.close()


# --------------------------------------------------------------------------
# OpenCode
# --------------------------------------------------------------------------

def _opencode_service() -> tuple[str, str]:
    candidates = [
        Path.home() / ".local/state/opencode/service.json",
        Path.home() / ".config/opencode/service.json",
    ]
    data: Optional[dict] = None
    for path in candidates:
        try:
            raw = path.read_text(encoding="utf-8")
        except OSError:
            continue
        try:
            obj = json.loads(raw)
        except ValueError:
            continue
        if isinstance(obj, dict) and obj.get("url") and obj.get("password"):
            data = obj
            break
    if not data:
        raise ProviderError("找不到 OpenCode 本地服务信息，请先启动 OpenCode。")
    return str(data["url"]).rstrip("/"), str(data["password"])


def _opencode_request(
    method: str,
    path: str,
    payload: Optional[dict] = None,
    timeout: float = 10.0,
) -> dict:
    url, password = _opencode_service()
    token = base64.b64encode(f"opencode:{password}".encode("utf-8")).decode("ascii")
    headers = {"Authorization": f"Basic {token}", "Accept": "application/json"}
    try:
        status, body = _json_request(
            f"{url}{path}", method=method, payload=payload, headers=headers, timeout=timeout
        )
    except ProviderError as exc:
        raise ProviderError(
            f"OpenCode 本地服务未运行或无法连接（{url}）：{exc}", status=0
        ) from exc
    text = body.decode("utf-8", "replace").strip()
    obj: Any = None
    if text:
        try:
            obj = json.loads(text)
        except ValueError:
            obj = None
    if status != 200:
        msg = _extract_error_message(body)
        if isinstance(obj, dict) and obj.get("reason") == "rate_limit":
            raise ProviderError(
                f"OpenCode 云端限流/额度受限（HTTP {status}）：{msg}", status=status
            )
        raise ProviderError(f"OpenCode 云端请求失败（HTTP {status}）：{msg}", status=status)
    if isinstance(obj, dict) and obj.get("_tag") and "message" in obj:
        raise ProviderError(f"OpenCode 云端错误：{obj['message']}", status=status)
    if not isinstance(obj, dict):
        raise ProviderError("OpenCode 返回了无法解析的内容")
    return obj


def list_opencode_models(timeout: float = 6.0) -> tuple[list[CloudModel], Optional[tuple[str, str]]]:
    """列出 OpenCode 里的云端对话模型及其可用 variants，以及默认模型。"""
    data = _opencode_request("GET", "/api/model", timeout=timeout)
    models: list[CloudModel] = []
    for item in data.get("data") or []:
        if not isinstance(item, dict):
            continue
        provider_id = item.get("providerID")
        model_id = item.get("id") or item.get("modelID")
        if not provider_id or not model_id:
            continue
        if provider_id == "ollama":
            continue
        if item.get("type", "chat") != "chat":
            continue
        if item.get("enabled") is False or item.get("disabled") is True:
            continue
        if item.get("status") not in (None, "active"):
            continue
        variants: list[str] = []
        for variant in item.get("variants") or []:
            if isinstance(variant, dict):
                vid = variant.get("id")
                if isinstance(vid, str) and vid and vid not in variants:
                    variants.append(vid)
        models.append(
            CloudModel(
                provider_id=str(provider_id),
                model_id=str(model_id),
                name=str(item.get("name") or model_id),
                variants=variants,
            )
        )
    # opencode-go 排在前面，同组按名称排序
    models.sort(key=lambda m: (0 if m.provider_id == "opencode-go" else 1, m.name.lower(), m.model_id))

    default_ref: Optional[tuple[str, str]] = None
    try:
        default_data = _opencode_request("GET", "/api/model/default", timeout=timeout)
        d = default_data.get("data") or {}
        if isinstance(d, dict) and d.get("providerID"):
            default_ref = (str(d["providerID"]), str(d.get("id") or d.get("modelID") or ""))
    except ProviderError:
        default_ref = None
    return models, default_ref


def opencode_generate(
    prompt: str,
    provider_id: str,
    model_id: str,
    variant: Optional[str] = None,
    timeout: float = 600.0,
) -> str:
    """调用 OpenCode 直连生成接口（非流式），返回完整回复文本。"""
    model_ref: dict[str, Any] = {"providerID": provider_id, "id": model_id}
    if variant:
        model_ref["variant"] = variant
    payload = {"prompt": prompt, "model": model_ref}

    # OpenCode 服务刚启动/刚切换 location 时，模型目录可能还没加载完，会瞬时返回
    # 404 ModelNotFound 或 502/503/504；连接失败（status=0）也值得重试。
    retryable_statuses = (0, 404, 500, 502, 503, 504)
    attempts = 3
    for attempt in range(attempts):
        try:
            data = _opencode_request(
                "POST", "/api/experimental/generate/text", payload=payload, timeout=timeout
            )
            break
        except ProviderError as exc:
            if exc.status not in retryable_statuses or attempt == attempts - 1:
                raise
            time.sleep(0.6 * (attempt + 1))
    else:  # pragma: no cover - 循环内必然 break 或 raise
        raise ProviderError("OpenCode 云端请求失败")
    inner = data.get("data")
    if not isinstance(inner, dict) or not isinstance(inner.get("text"), str):
        raise ProviderError("OpenCode 云端返回格式异常（缺少 data.text）")
    return inner["text"]
