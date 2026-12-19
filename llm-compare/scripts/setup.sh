#!/bin/bash
# 一键准备环境：Python 3.13 + venv + 依赖（打包和安装交给根目录的 AppInstaller.app）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PY="${PYTHON_BIN:-/opt/homebrew/opt/python@3.13/bin/python3.13}"

if [ ! -x "$PY" ]; then
    echo "==> 安装 python@3.13（Homebrew）"
    brew install python@3.13
fi

if [ ! -d "$ROOT/.venv" ]; then
    echo "==> 创建虚拟环境"
    "$PY" -m venv "$ROOT/.venv"
fi

echo "==> 安装依赖"
"$ROOT/.venv/bin/python" -m pip install -q --upgrade pip
"$ROOT/.venv/bin/python" -m pip install -q -r "$ROOT/requirements.txt"
touch "$ROOT/.venv/.ready"

echo
echo "环境准备完成。用仓库根目录的 AppInstaller.app 构建并安装，例如："
echo "    ./AppInstaller.app/Contents/MacOS/AppInstaller --build llm-compare"
echo "然后 open apps/LLMCompare.app（也可以在安装器窗口的应用列表里点开）"
