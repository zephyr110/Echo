#!/usr/bin/env bash
# 打包 dist/Echo.app：SwiftUI 可执行文件 + 内嵌 echo-server（本地模式 sidecar）
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
VERSION="${VERSION:-0.1.0}"
APP="dist/Echo.app"
XCFF="apps/macos/Vendor/CEchoCrypto.xcframework"

# 缺少产物或 Rust 源码有更新时先重建 XCFramework
if [ ! -d "$XCFF" ] || [ -n "$(find crates/echo-crypto -type f -newer "$XCFF" -print -quit)" ]; then
  bash scripts/build-crypto-xcframework.sh
fi

cargo build --release -p echo-server
(cd apps/macos && swift build -c "$CONFIG")
BIN_DIR="$(cd apps/macos && swift build -c "$CONFIG" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/EchoApp" "$APP/Contents/MacOS/EchoApp"
cp target/release/echo-server "$APP/Contents/MacOS/echo-server"

ICONSET="$(mktemp -d)/AppIcon.iconset"
swift scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleExecutable</key><string>EchoApp</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>studio.echo.app</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Echo</string>
    <key>CFBundleDisplayName</key><string>Echo</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.social-networking</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP/Contents/MacOS/echo-server"
codesign --force --sign - "$APP"
echo "built $APP"
du -sh "$APP"

# dmg 内含 .app 与 /Applications 软链，拖入即可安装
STAGING="$(mktemp -d)"
cp -R "$APP" "$STAGING/Echo.app"
ln -s /Applications "$STAGING/Applications"
rm -f dist/Echo.dmg
hdiutil create -quiet -volname Echo -srcfolder "$STAGING" -ov -format UDZO dist/Echo.dmg
rm -rf "$STAGING"
echo "built dist/Echo.dmg"
du -sh dist/Echo.dmg
