#!/bin/bash
# 本地调试启动入口：源码比二进制新时自动重新构建（含签名），再启动 WebFilm。
set -euo pipefail

cd "$(dirname "$0")/.."

BINARY=".build/release/WebFilm"
NEED_BUILD=0

if [ ! -x "$BINARY" ]; then
    NEED_BUILD=1
else
    if [ -n "$(find Sources Package.swift Support scripts \
        ../PlayerKit/Sources ../PlayerKit/Package.swift \
        ../MovieDb/Sources ../MovieDb/Package.swift \
        ../KeychainKit/Sources ../KeychainKit/Package.swift \
        ../LanLink/Sources ../LanLink/Package.swift \
        ../LayoutKit/Sources ../LayoutKit/Package.swift \
        ../GestureKit/Sources ../GestureKit/Package.swift \
        -newer "$BINARY" -type f -print -quit 2>/dev/null)" ]; then
        NEED_BUILD=1
    fi
fi

if [ "$NEED_BUILD" = "1" ]; then
    if ! ./scripts/setup.sh; then
        echo "构建失败，尝试启动已有版本…" >&2
        if [ ! -x "$BINARY" ]; then
            exit 1
        fi
    fi
fi

exec "$PWD/$BINARY"
