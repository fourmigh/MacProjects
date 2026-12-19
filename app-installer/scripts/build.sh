#!/bin/bash
# 编译 AppInstaller.swift，生成仓库根目录的 AppInstaller.app（ad-hoc 签名）
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
APP="$REPO/AppInstaller.app"
STAGE="$REPO/.AppInstaller.app.build.$$"
SRC="$HERE/Sources/AppInstaller.swift"
BUNDLE_ID="com.caojun.appinstaller"

cleanup() {
    rm -rf "$STAGE"
}
trap cleanup EXIT

if [ ! -f "$SRC" ]; then
    echo "找不到源码：$SRC" >&2
    exit 1
fi

echo "==> 编译 AppInstaller"
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"

/usr/bin/swiftc -O -swift-version 5 -framework AppKit \
    -o "$STAGE/Contents/MacOS/AppInstaller" "$SRC"

cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>AppInstaller</string>
    <key>CFBundleDisplayName</key>     <string>应用安装器</string>
    <key>CFBundleIdentifier</key>      <string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key>      <string>AppInstaller</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>0.1.0</string>
    <key>CFBundleVersion</key>         <string>1</string>
    <key>LSMinimumSystemVersion</key>  <string>12.0</string>
    <key>LSApplicationCategoryType</key> <string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key> <true/>
</dict>
</plist>
PLIST

printf 'APPL????' > "$STAGE/Contents/PkgInfo"

echo "==> 签名 AppInstaller.app"
/usr/bin/codesign --force --sign - --identifier "$BUNDLE_ID" "$STAGE" >/dev/null 2>&1 || \
    /usr/bin/codesign --force --sign - "$STAGE"

rm -rf "$APP"
mv "$STAGE" "$APP"
trap - EXIT

echo "已生成 $APP"
