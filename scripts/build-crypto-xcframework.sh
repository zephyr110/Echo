#!/usr/bin/env bash
# 构建 echo-crypto 静态库并打包为 SwiftPM 可用的 XCFramework。
# 默认切片：宿主 macOS + 已安装 Rust 目标里的 iOS 模拟器/真机（rustup target add aarch64-apple-ios-sim aarch64-apple-ios）。
# 设置 ECHO_CRYPTO_TARGET 可只构建单个目标（旧行为）。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
case "$(uname -m)" in
  arm64) HOST_TARGET="aarch64-apple-darwin" ;;
  x86_64) HOST_TARGET="x86_64-apple-darwin" ;;
  *) echo "unsupported host arch: $(uname -m)" >&2; exit 1 ;;
esac
OUT="apps/macos/Vendor/CEchoCrypto.xcframework"
HEADERS="crates/echo-crypto/include"

if [ -n "${ECHO_CRYPTO_TARGET:-}" ]; then
  TARGETS=("$ECHO_CRYPTO_TARGET")
else
  TARGETS=("$HOST_TARGET")
  # 只有 rustup 管理的工具链才有 target 列表；Homebrew 的 cargo-only 工具链直接只建宿主切片
  if command -v rustup >/dev/null 2>&1; then
    INSTALLED="$(rustup target list --installed)"
    for t in aarch64-apple-ios-sim aarch64-apple-ios; do
      if printf '%s\n' "$INSTALLED" | grep -qx "$t"; then
        TARGETS+=("$t")
      fi
    done
  fi
fi

ARGS=()
for t in "${TARGETS[@]}"; do
  cargo build -p echo-crypto --release --target "$t"
  ARGS+=(-library "target/$t/release/libecho_crypto.a" -headers "$HEADERS")
done

rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"
xcodebuild -create-xcframework "${ARGS[@]}" -output "$OUT"
echo "built $OUT (${TARGETS[*]})"
