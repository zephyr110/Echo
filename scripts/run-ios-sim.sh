#!/usr/bin/env bash
# 在 iOS 模拟器上安装并启动 dist-ios/Echo.app（headless 启动，不弹 Simulator 窗口）
# 用法：scripts/run-ios-sim.sh [设备名（默认 "iPhone 17 Pro"）] [传给 App 的启动参数…]
set -euo pipefail
cd "$(dirname "$0")/.."
APP="dist-ios/Echo.app"
BUNDLE_ID="studio.echo.mobile"
DEVICE="${1:-iPhone 17 Pro}"
if [ $# -gt 0 ]; then shift; fi
[ -d "$APP" ] || { echo "先执行 scripts/build-ios.sh 生成 $APP" >&2; exit 1; }
# 按设备名精确匹配（grep -F 不做正则解释）；优先已启动的那台，避免同名跨 runtime 选到别的实例
UDID="$(xcrun simctl list devices booted | grep -F "    ${DEVICE} (" | head -1 | grep -oE '[0-9A-F-]{36}' || true)"
if [ -z "$UDID" ]; then
  UDID="$(xcrun simctl list devices available | grep -F "    ${DEVICE} (" | head -1 | grep -oE '[0-9A-F-]{36}' || true)"
fi
[ -n "$UDID" ] || { echo "未找到可用模拟器：$DEVICE" >&2; exit 1; }
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install "$UDID" "$APP"
xcrun simctl launch "$UDID" "$BUNDLE_ID" "$@"
echo "UDID=$UDID"
