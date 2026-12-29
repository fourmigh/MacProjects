#!/bin/bash
# 首次构建 TrackpadGestures（Release）。依赖 Command Line Tools 自带的 swift。
set -euo pipefail

cd "$(dirname "$0")/.."

echo "==> 校验本地化文案"
for strings in Resources/*.lproj/*.strings; do
    [ -f "$strings" ] || continue
    /usr/bin/plutil -lint "$strings" >/dev/null
done

echo "==> 构建 TrackpadGestures"
/usr/bin/swift build -c release \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$PWD/Support/Info.plist"

# 用固定的本地证书签名真实运行的二进制（优先环境变量，其次自动查找默认证书，找不到回退 ad-hoc）
IDENTITY="${TRACKPADGESTURES_CODESIGN_IDENTITY:-${CODESIGN_IDENTITY:-}}"
if [ -z "$IDENTITY" ]; then
    IDENTITY=$(/usr/bin/security find-identity -v -p codesigning 2>/dev/null \
        | /usr/bin/sed -n 's/.*"\(Caojun Local Code Signing\)"/\1/p' \
        | /usr/bin/head -1 || true)
fi
if [ -n "$IDENTITY" ]; then
    echo "==> 签名 TrackpadGestures（${IDENTITY}）"
    /usr/bin/codesign --force --sign "$IDENTITY" --identifier com.caojun.trackpadgestures \
        "$PWD/.build/release/TrackpadGestures"
    /usr/bin/codesign --verify --strict "$PWD/.build/release/TrackpadGestures"
else
    echo "==> 未找到本地代码签名证书，使用 ad-hoc 签名"
fi

echo "==> 构建完成：.build/release/TrackpadGestures"
