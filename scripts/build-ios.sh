#!/usr/bin/env bash
# 打包 iOS 模拟器版 dist-ios/Echo.app（手打包，无 Xcode 工程）：
#   SwiftPM 用 iphonesimulator SDK 交叉编译 EchoMobile + EchoKit（CEchoCrypto 含 iOS 切片），
#   再拼接 Info.plist、actool 图标、ad-hoc 签名。用 scripts/run-ios-sim.sh 安装到模拟器并启动。
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-debug}"
VERSION="${VERSION:-0.1.0}"
APP="dist-ios/Echo.app"
XCFF="apps/macos/Vendor/CEchoCrypto.xcframework"
SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"
TRIPLE="${IOS_TRIPLE:-arm64-apple-ios18.0-simulator}"
MIN_OS="${IOS_MIN_OS:-18.0}"

# 缺 iOS 模拟器切片或 Rust 源码有更新时重建 XCFramework
if [ ! -d "$XCFF/ios-arm64-simulator" ] || [ -n "$(find crates/echo-crypto -type f -newer "$XCFF" -print -quit)" ]; then
  bash scripts/build-crypto-xcframework.sh
  if [ ! -d "$XCFF/ios-arm64-simulator" ]; then
    echo "CEchoCrypto.xcframework 缺少 ios-arm64-simulator 切片：先执行 rustup target add aarch64-apple-ios-sim" >&2
    exit 1
  fi
fi

(cd apps/ios && swift build -c "$CONFIG" --product EchoMobile --triple "$TRIPLE" --sdk "$SDK")
BIN="$(cd apps/ios && swift build -c "$CONFIG" --triple "$TRIPLE" --sdk "$SDK" --show-bin-path)/EchoMobile"
[ -f "$BIN" ] || { echo "missing binary: $BIN" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP"
cp "$BIN" "$APP/EchoMobile"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# 图标：复用 macOS 的 make-icon.swift 生成 1024 图，再交给 actool 编成 iOS 资源
ASSETS="$TMP_DIR/Assets.xcassets"
mkdir -p "$ASSETS/AppIcon.appiconset"
swift scripts/make-icon.swift "$TMP_DIR/AppIcon.iconset"
cp "$TMP_DIR/AppIcon.iconset/icon_512x512@2x.png" "$ASSETS/AppIcon.appiconset/icon-1024.png"
cat > "$ASSETS/Contents.json" <<'JSON'
{"info":{"author":"xcode","version":1}}
JSON
cat > "$ASSETS/AppIcon.appiconset/Contents.json" <<'JSON'
{
  "images" : [
    {
      "filename" : "icon-1024.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON
xcrun actool "$ASSETS" \
  --compile "$APP" \
  --platform iphonesimulator \
  --minimum-deployment-target "$MIN_OS" \
  --app-icon AppIcon \
  --output-partial-info-plist "$TMP_DIR/assetcatalog-info.plist" >/dev/null

cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleExecutable</key><string>EchoMobile</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>studio.echo.mobile</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Echo</string>
    <key>CFBundleDisplayName</key><string>Echo</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSRequiresIPhoneOS</key><true/>
    <key>MinimumOSVersion</key><string>${MIN_OS}</string>
    <key>UIDeviceFamily</key><array><integer>1</integer></array>
    <key>UILaunchScreen</key><dict/>
    <key>UIApplicationSceneManifest</key>
    <dict>
        <key>UIApplicationSupportsMultipleScenes</key><false/>
    </dict>
    <key>UISupportedInterfaceOrientations</key>
    <array><string>UIInterfaceOrientationPortrait</string></array>
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "built $APP"
du -sh "$APP"
