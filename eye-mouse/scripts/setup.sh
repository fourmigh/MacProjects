#!/bin/bash
# 一键准备环境：Python 3.13 + venv + 依赖 + 模型（打包和安装交给根目录的 AppInstaller.app）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PY="${PYTHON_BIN:-/opt/homebrew/opt/python@3.13/bin/python3.13}"
MODEL_URL="https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task"
MODEL="$ROOT/models/face_landmarker.task"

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

if [ ! -f "$MODEL" ]; then
    echo "==> 下载 Face Landmarker 模型"
    mkdir -p "$ROOT/models"
    curl -sSL -o "$MODEL" "$MODEL_URL"
fi
echo "    模型: $(shasum -a 256 "$MODEL" | awk '{print $1}')"

echo
echo "环境准备完成。用仓库根目录的 AppInstaller.app 构建并安装，例如："
echo "    ./AppInstaller.app/Contents/MacOS/AppInstaller --build eye-mouse"
echo "然后 open apps/EyeMouse.app（也可以在安装器窗口的应用列表里点开）"
