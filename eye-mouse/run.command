#!/bin/bash
# 在终端里跑（方便看日志）。第一次会弹相机授权，授予「终端」。
cd "$(dirname "$0")"
exec .venv/bin/python -m eye_mouse.main "$@"
