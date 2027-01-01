#!/bin/bash
# 编译 AppInstaller.swift，生成仓库根目录的 AppInstaller.app（ad-hoc 签名）
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
APP="$REPO/AppInstaller.app"
STAGE="$REPO/.AppInstaller.app.build.$$"
SRC="$HERE/Sources/AppInstaller.swift"
RESOURCES="$HERE/Resources"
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

# 本地化资源：每个 <语言>.lproj 先校验 .strings 格式，再原样拷进 Contents/Resources/
if [ -d "$RESOURCES" ]; then
    for lproj in "$RESOURCES"/*.lproj; do
        [ -d "$lproj" ] || continue
        for strings in "$lproj"/*.strings; do
            [ -f "$strings" ] || continue
            if ! /usr/bin/plutil -lint "$strings" >/dev/null; then
                echo "本地化文件格式有误：$strings" >&2
                exit 1
            fi
        done
        /bin/cp -R "$lproj" "$STAGE/Contents/Resources/"
    done
fi

cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>AppInstaller</string>
    <key>CFBundleDisplayName</key>     <string>应用安装器</string>
    <key>CFBundleDevelopmentRegion</key> <string>zh-Hans</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh-Hans</string>
        <string>en</string>
    </array>
    <key>CFBundleIdentifier</key>      <string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key>      <string>AppInstaller</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>0.1.0</string>
    <key>CFBundleVersion</key>         <string>1</string>
    <key>LSMinimumSystemVersion</key>  <string>12.0</string>
    <key>LSApplicationCategoryType</key> <string>public.app-category.utilities</string>
    <key>LSUIElement</key>              <true/>
    <key>NSHighResolutionCapable</key> <true/>
</dict>
</plist>
PLIST

printf 'APPL????' > "$STAGE/Contents/PkgInfo"

# 优先使用固定的本地签名证书（环境变量或自动查找），找不到回退 ad-hoc
SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY=$(/usr/bin/security find-identity -v -p codesigning 2>/dev/null \
        | /usr/bin/sed -n 's/.*"\(Caojun Local Code Signing\)"/\1/p' \
        | /usr/bin/head -1 || true)
fi
if [ -n "$SIGN_IDENTITY" ]; then
    echo "==> 签名 AppInstaller.app（${SIGN_IDENTITY}）"
    /usr/bin/codesign --force --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$STAGE"
else
    echo "==> 签名 AppInstaller.app（ad-hoc）"
    /usr/bin/codesign --force --sign - --identifier "$BUNDLE_ID" "$STAGE" >/dev/null 2>&1 || \
        /usr/bin/codesign --force --sign - "$STAGE"
fi

rm -rf "$APP"
mv "$STAGE" "$APP"
trap - EXIT

echo "已生成 $APP"
