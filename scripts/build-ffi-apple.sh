#!/usr/bin/env bash
# 把 control 端公共内核（crates/limon-client）打成 LimonCore.xcframework，并用 uniffi-bindgen 生成 Swift 绑定。
#   scripts/build-ffi-apple.sh [--debug] [--ios]
# 产物（不入库，.gitignore 已忽略，由本脚本生成）：
#   control/apple/LimonKit/Vendor/LimonCore.xcframework      macOS 通用（arm64 + x86_64）；--ios 时加 iOS 真机与模拟器（arm64 + x86_64）切片
#   control/apple/LimonKit/Sources/LimonCore/LimonCore.swift  uniffi 生成的 Swift 绑定（module_name=LimonCore，C 模块 limon_clientFFI）
# Swift 包 control/apple/LimonKit 里 `import LimonCore` 即可使用。
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
PROFILE=release
CARGO_FLAG=(--release)
IOS=0
for a in "$@"; do
  case "$a" in
    --debug) PROFILE=debug; CARGO_FLAG=() ;;
    --ios) IOS=1 ;;
    *) echo "未知参数：$a" >&2; exit 2 ;;
  esac
done
export MACOSX_DEPLOYMENT_TARGET=13.0
export IPHONEOS_DEPLOYMENT_TARGET=16.0
LIB=liblimon_client

need_target() {
  rustup target list --installed | grep -q "^$1$" || rustup target add "$1"
}

MAC_TARGETS=(aarch64-apple-darwin x86_64-apple-darwin)
for t in "${MAC_TARGETS[@]}"; do
  need_target "$t"
  echo "编译内核 ${t}（${PROFILE}）…"
  cargo build -p limon-client --lib ${CARGO_FLAG[@]+"${CARGO_FLAG[@]}"} --target "$t"
done

OUT="$ROOT/target/apple-ffi"
rm -rf "$OUT" && mkdir -p "$OUT/macos" "$OUT/headers" "$OUT/swift"
lipo -create \
  "$ROOT/target/aarch64-apple-darwin/$PROFILE/$LIB.a" \
  "$ROOT/target/x86_64-apple-darwin/$PROFILE/$LIB.a" \
  -output "$OUT/macos/$LIB.a"

# 生成绑定：用刚编好的本机架构动态库读取 uniffi 元数据（不用 target/$PROFILE 下可能过期的那份）
cargo build -p limon-client --features bindgen --bin uniffi-bindgen ${CARGO_FLAG[@]+"${CARGO_FLAG[@]}"}
HOST_TRIPLE="$(rustc -vV | sed -n 's/^host: //p')"
HOST_DYLIB="$ROOT/target/$HOST_TRIPLE/$PROFILE/$LIB.dylib"
[ -f "$HOST_DYLIB" ] || { echo "找不到 $HOST_DYLIB" >&2; exit 1; }
"$ROOT/target/$PROFILE/uniffi-bindgen" generate --library "$HOST_DYLIB" --language swift --out-dir "$OUT/swift" >/dev/null
[ -f "$OUT/swift/LimonCore.swift" ] || { echo "uniffi 没有生成 LimonCore.swift（检查 crates/limon-client/uniffi.toml）" >&2; exit 1; }
cp "$OUT/swift/limon_clientFFI.h" "$OUT/headers/"
cp "$OUT/swift/limon_clientFFI.modulemap" "$OUT/headers/module.modulemap"

ARGS=(-library "$OUT/macos/$LIB.a" -headers "$OUT/headers")
if [ "$IOS" = 1 ]; then
  for t in aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios; do
    need_target "$t"
    echo "编译内核 ${t}（${PROFILE}）…"
    cargo build -p limon-client --lib ${CARGO_FLAG[@]+"${CARGO_FLAG[@]}"} --target "$t"
  done
  mkdir -p "$OUT/ios" "$OUT/ios-sim"
  cp "$ROOT/target/aarch64-apple-ios/$PROFILE/$LIB.a" "$OUT/ios/"
  lipo -create \
    "$ROOT/target/aarch64-apple-ios-sim/$PROFILE/$LIB.a" \
    "$ROOT/target/x86_64-apple-ios/$PROFILE/$LIB.a" \
    -output "$OUT/ios-sim/$LIB.a"
  ARGS+=(-library "$OUT/ios/$LIB.a" -headers "$OUT/headers" -library "$OUT/ios-sim/$LIB.a" -headers "$OUT/headers")
fi

KIT="$ROOT/control/apple/LimonKit"
DEST="$KIT/Vendor/LimonCore.xcframework"
rm -rf "$DEST"
mkdir -p "$(dirname "$DEST")" "$KIT/Sources/LimonCore"
xcodebuild -create-xcframework "${ARGS[@]}" -output "$DEST" >/dev/null
cp "$OUT/swift/LimonCore.swift" "$KIT/Sources/LimonCore/LimonCore.swift"
echo "已生成 ${DEST#$ROOT/}（$( [ "$IOS" = 1 ] && echo "macOS + iOS" || echo "macOS" )）"
echo "已生成 control/apple/LimonKit/Sources/LimonCore/LimonCore.swift"
