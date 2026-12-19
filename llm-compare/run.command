#!/bin/bash
# 在终端里跑（方便看日志）。
cd "$(dirname "$0")"
exec .venv/bin/python -m llm_compare.main "$@"
