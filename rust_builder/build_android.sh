#!/usr/bin/env bash
# YETV PLUS · 编译 Rust 液态玻璃引擎并把 .so 放进 Flutter Android 工程
#
# 用法（CI / 本地均可）：
#   bash rust_builder/build_android.sh
#
# 需要：rustup + cargo-ndk + Android NDK（ANDROID_NDK_HOME 或自动探测）
# 产物：android/app/src/main/jniLibs/<abi>/libyetv_glass.so
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CRATE="$ROOT/rust"
JNI="$ROOT/android/app/src/main/jniLibs"

echo "==> 工程根目录: $ROOT"

# 自动探测 NDK（AGP 9 首次运行会装到 $ANDROID_HOME/ndk/<version>）
if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
  SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
  if [[ -n "$SDK" && -d "$SDK/ndk" ]]; then
    CANDIDATE="$(ls -1d "$SDK"/ndk/* 2>/dev/null | sort -V | tail -1 || true)"
    if [[ -n "$CANDIDATE" ]]; then
      export ANDROID_NDK_HOME="$CANDIDATE"
    fi
  fi
fi
if [[ -z "${ANDROID_NDK_HOME:-}" && -d "${ANDROID_HOME:-}/ndk-bundle" ]]; then
  export ANDROID_NDK_HOME="${ANDROID_HOME}/ndk-bundle"
fi
echo "==> ANDROID_NDK_HOME: ${ANDROID_NDK_HOME:-<未设置>}"

if ! command -v cargo-ndk >/dev/null 2>&1; then
  echo "==> 安装 cargo-ndk"
  cargo install cargo-ndk --locked
fi

# 三个主流 ABI（与 Luna release 一致；arm64 覆盖绝大多数真机）
TARGETS=(arm64-v8a armeabi-v7a x86_64)
RUST_TARGETS=(aarch64-linux-android armv7-linux-androideabi x86_64-linux-android)

for t in "${RUST_TARGETS[@]}"; do
  rustup target add "$t" >/dev/null 2>&1 || true
done

mkdir -p "$JNI"
cd "$CRATE"
cargo ndk \
  -t arm64-v8a -t armeabi-v7a -t x86_64 \
  -o "$JNI" \
  build --release

echo "==> 产物清单："
for abi in "${TARGETS[@]}"; do
  so="$JNI/$abi/libyetv_glass.so"
  if [[ -f "$so" ]]; then
    printf '    %-16s %s bytes\n' "$abi" "$(stat -c%s "$so")"
  else
    echo "    !! 缺少 $so"
    exit 1
  fi
done
echo "==> Rust 液态玻璃引擎构建完成"
