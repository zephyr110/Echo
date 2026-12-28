#!/usr/bin/env bash
# 构建 echo-crypto 静态库并打包为 SwiftPM 可用的 XCFramework（仅当前宿主架构）。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
case "$(uname -m)" in
  arm64) DEFAULT_TARGET="aarch64-apple-darwin" ;;
  x86_64) DEFAULT_TARGET="x86_64-apple-darwin" ;;
  *) echo "unsupported host arch: $(uname -m)" >&2; exit 1 ;;
esac
TARGET="${ECHO_CRYPTO_TARGET:-$DEFAULT_TARGET}"
OUT="apps/macos/Vendor/CEchoCrypto.xcframework"

cargo build -p echo-crypto --release --target "$TARGET"
rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"
xcodebuild -create-xcframework \
  -library "target/$TARGET/release/libecho_crypto.a" \
  -headers crates/echo-crypto/include \
  -output "$OUT"
echo "built $OUT"
