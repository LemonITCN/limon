#!/usr/bin/env bash
# 构建 Apple 端全部产物（docs/release.md）：
#   Limon.app（control，macOS 通用二进制）、Limon Worker.app（内含 limon-worker）、Limon Server.app（内含 limon-server）、
#   iOS 未签名 IPA。
#
#   scripts/build-apple.sh [--no-ios] [--skip-renderer] [--skip-ffi] [--skip-rust]
#     --no-ios         不出 iOS IPA（内核也只编 macOS 切片）
#     --skip-renderer  不重新构建对话渲染器（用已有的 control/shared/renderer/dist/renderer.html）
#     --skip-ffi       不重新构建内核（用已有的 control/apple/LimonKit/Vendor/LimonCore.xcframework）
#     --skip-rust      不重新编 limon-worker / limon-server（用 target/apple-build/bin 里已有的通用二进制）
#
# 产物放进 out/：
#   limon-control-<v>-macos-universal.zip   Limon-Worker-App-<v>-macos.zip   Limon-Server-App-<v>-macos.zip   limon-control-<v>-ios.ipa
# 版本：环境变量 LIMON_VERSION（默认 Cargo.toml 的 workspace 版本）；构建号 LIMON_BUILD（默认 年月日时分）。
# 签名：环境变量 LIMON_MACOS_SIGN_IDENTITY 存在时用它签（deep、hardened runtime、entitlements），否则临时签名（ad-hoc）。
#   CI 先用 scripts/ci-macos-keychain.sh 导入证书。三个 App 用同一身份，系统授权在升级后保留（docs/spec.md 11）。
# 需要：Xcode 15+（本机 27.2）、Rust（rustup 自动补 target）、Node 20+（渲染器与管理后台）。
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
IOS=1
SKIP_RENDERER=0
SKIP_FFI=0
SKIP_RUST=0
for a in "$@"; do
  case "$a" in
    --no-ios) IOS=0 ;;
    --skip-renderer) SKIP_RENDERER=1 ;;
    --skip-ffi) SKIP_FFI=1 ;;
    --skip-rust) SKIP_RUST=1 ;;
    *) echo "未知参数：$a" >&2; exit 2 ;;
  esac
done

VERSION="${LIMON_VERSION:-$(sed -n '/^\[workspace.package\]/,/^\[/s/^version *= *"\(.*\)"/\1/p' Cargo.toml | head -1)}"
VERSION="${VERSION#v}"
BUILD="${LIMON_BUILD:-$(date +%Y%m%d%H%M)}"
WORK="$ROOT/target/apple-build"
OUT="$ROOT/out"
IDENTITY="${LIMON_MACOS_SIGN_IDENTITY:-}"
export MACOSX_DEPLOYMENT_TARGET=13.0
mkdir -p "$WORK" "$OUT"
echo "Limon Apple 端 ${VERSION}（构建 ${BUILD}），签名：${IDENTITY:-临时签名}"

step() { echo; echo "==> $*"; }

# ---------------- 1. 对话渲染器 ----------------
if [ "$SKIP_RENDERER" = 0 ]; then
  step "构建对话渲染器"
  scripts/build-renderer.sh
fi
RENDERER="$ROOT/control/shared/renderer/dist/renderer.html"
[ -f "$RENDERER" ] || { echo "缺少 ${RENDERER}（先运行 scripts/build-renderer.sh）" >&2; exit 1; }

# 柠檬宝宝图（scripts/brand/gen-brand.py 生成）同步进 LimonKit 资源，Mac 与 iOS 都从这里取
for s in 256 512; do
  cmp -s "assets/brand/limon-mascot-$s.png" "control/apple/LimonKit/Sources/LimonKit/Resources/limon-mascot-$s.png" \
    || cp "assets/brand/limon-mascot-$s.png" "control/apple/LimonKit/Sources/LimonKit/Resources/"
done
# 内置浏览器注入脚本同步进 LimonKit 资源（不能用符号链接：打进 .app 后指向不存在的路径，签名失败）
cmp -s control/shared/browser/agent.js control/apple/LimonKit/Sources/LimonKit/Resources/limon-agent.js \
  || cp control/shared/browser/agent.js control/apple/LimonKit/Sources/LimonKit/Resources/limon-agent.js

# ---------------- 2. 内核 LimonCore.xcframework ----------------
if [ "$SKIP_FFI" = 0 ]; then
  step "构建内核 LimonCore.xcframework"
  if [ "$IOS" = 1 ]; then scripts/build-ffi-apple.sh --ios; else scripts/build-ffi-apple.sh; fi
fi
[ -f control/apple/LimonKit/Vendor/LimonCore.xcframework/Info.plist ] || { echo "缺少内核（先运行 scripts/build-ffi-apple.sh）" >&2; exit 1; }

# ---------------- 3. limon-worker / limon-server 通用二进制 ----------------
BIN="$WORK/bin"
if [ "$SKIP_RUST" = 0 ]; then
  step "编译 limon-worker、limon-server（arm64 + x86_64）"
  if [ ! -f server/web/dist/index.html ]; then
    echo "构建管理后台（server/web）…"
    (cd server/web && { npm ci --no-audit --no-fund 2>/dev/null || npm install --no-audit --no-fund; } && npx vite build >/dev/null)
  fi
  for t in aarch64-apple-darwin x86_64-apple-darwin; do
    rustup target list --installed | grep -q "^$t$" || rustup target add "$t"
    cargo build --release -p limon-worker -p limon-server --target "$t"
  done
  mkdir -p "$BIN"
  for b in limon-worker limon-server; do
    lipo -create "target/aarch64-apple-darwin/release/$b" "target/x86_64-apple-darwin/release/$b" -output "$BIN/$b"
  done
fi
for b in limon-worker limon-server; do
  [ -x "$BIN/$b" ] || { echo "缺少 $BIN/${b}（去掉 --skip-rust 重新编）" >&2; exit 1; }
done

# ---------------- 4. macOS App ----------------
# 用 1024 的 png 生成 .icns
make_icns() { # <png> <输出 .icns>
  local set="$WORK/icon.iconset"
  rm -rf "$set" && mkdir -p "$set"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$1" --out "$set/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) "$1" --out "$set/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$set" -o "$2"
  rm -rf "$set"
}

# SwiftPM 包分别编 arm64 与 x86_64，lipo 成通用二进制
swift_universal() { # <包目录> <产品名> <输出文件>
  local pkg="$1" product="$2" out="$3" scratch="$WORK/swiftpm-$2" bins=()
  for arch in arm64 x86_64; do
    echo "编译 ${product}（${arch}）…"
    local log="$scratch-$arch.log"
    mkdir -p "$scratch"
    if ! swift build -c release --arch "$arch" --package-path "$pkg" --scratch-path "$scratch" --product "$product" >"$log" 2>&1; then
      grep -E "error" "$log" | head -40 >&2
      echo "编译失败：$product ${arch}（完整日志 ${log}）" >&2
      exit 1
    fi
    local binpath
    binpath="$(swift build -c release --arch "$arch" --package-path "$pkg" --scratch-path "$scratch" --show-bin-path)"
    cp "$binpath/$product" "$scratch/$product-$arch"
    bins+=("$scratch/$product-$arch")
    RESDIR="$binpath"
  done
  lipo -create "${bins[@]}" -output "$out"
  xcrun strip -x "$out"
}

sign_app() { # <App> <entitlements> [内嵌程序 标识]
  local app="$1" ent="$2" helper="${3:-}" hid="${4:-}"
  local id="${IDENTITY:--}"
  codesign --force --deep --options runtime --timestamp=none --entitlements "$ent" --sign "$id" "$app"
  if [ -n "$helper" ]; then
    # 内嵌的命令行程序单独用 App 的标识签，系统授权（屏幕录制、辅助功能）认同一个身份
    codesign --force --options runtime --timestamp=none --entitlements "$ent" --identifier "$hid" --sign "$id" "$app/Contents/MacOS/$helper"
    codesign --force --options runtime --timestamp=none --entitlements "$ent" --sign "$id" "$app"
  fi
  codesign --verify --deep --strict "$app"
}

assemble() { # <包目录> <产品名> <App 名> <图标 png> <内嵌程序或空>
  local pkg="$1" product="$2" name="$3" icon="$4" helper="${5:-}"
  local app="$WORK/apps/$name.app"
  step "组装 $name.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  swift_universal "$pkg" "$product" "$app/Contents/MacOS/$product"
  sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" "$pkg/Packaging/Info.plist" > "$app/Contents/Info.plist"
  printf 'APPL????' > "$app/Contents/PkgInfo"
  make_icns "$icon" "$app/Contents/Resources/AppIcon.icns"
  # SwiftPM 资源包（LimonKit 的图标等）
  for b in "$RESDIR"/*.bundle; do
    [ -e "$b" ] && cp -R "$b" "$app/Contents/Resources/"
  done
  if [ -n "$helper" ]; then
    cp "$BIN/$helper" "$app/Contents/MacOS/$helper"
    chmod 755 "$app/Contents/MacOS/$helper"
  fi
  APP="$app"
}

rm -rf "$WORK/apps" && mkdir -p "$WORK/apps"

assemble control/macos Limon Limon assets/brand/limon-macos-1024.png
cp "$RENDERER" "$APP/Contents/Resources/renderer.html"
sign_app "$APP" control/macos/Packaging/Limon.entitlements
CONTROL_APP="$APP"

assemble worker/macos LimonWorker "Limon Worker" assets/brand/limon-worker-macos-1024.png limon-worker
cp assets/brand/tray-template-16.png assets/brand/tray-template-32.png assets/brand/tray-template-44.png "$APP/Contents/Resources/"
cp assets/brand/limon-mascot-256.png "$APP/Contents/Resources/"   # 窗口头部的柠檬宝宝
sign_app "$APP" worker/macos/Packaging/LimonWorker.entitlements limon-worker cn.lemonit.limon.worker
WORKER_APP="$APP"

assemble server-gui/macos LimonServer "Limon Server" assets/brand/limon-server-macos-1024.png limon-server
cp assets/brand/tray-template-16.png assets/brand/tray-template-32.png assets/brand/tray-template-44.png "$APP/Contents/Resources/"
cp assets/brand/limon-mascot-256.png "$APP/Contents/Resources/"   # 窗口头部的柠檬宝宝
sign_app "$APP" server-gui/macos/Packaging/LimonServer.entitlements limon-server cn.lemonit.limon.server
SERVER_APP="$APP"

# 构建目录里的副本不登记到启动服务（避免系统里出现多份同名应用）
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for a in "$CONTROL_APP" "$WORKER_APP" "$SERVER_APP"; do "$LSREGISTER" -u "$a" >/dev/null 2>&1 || true; done

step "打包 macOS"
rm -f "$OUT/limon-control-$VERSION-macos-universal.zip" "$OUT/Limon-Worker-App-$VERSION-macos.zip" "$OUT/Limon-Server-App-$VERSION-macos.zip"
(cd "$WORK/apps" && ditto -c -k --sequesterRsrc --keepParent "Limon.app" "$OUT/limon-control-$VERSION-macos-universal.zip")
(cd "$WORK/apps" && ditto -c -k --sequesterRsrc --keepParent "Limon Worker.app" "$OUT/Limon-Worker-App-$VERSION-macos.zip")
(cd "$WORK/apps" && ditto -c -k --sequesterRsrc --keepParent "Limon Server.app" "$OUT/Limon-Server-App-$VERSION-macos.zip")
for a in "$CONTROL_APP" "$WORKER_APP" "$SERVER_APP"; do
  for f in "$a/Contents/MacOS/"*; do
    echo "$(basename "$a")/$(basename "$f")：$(lipo -archs "$f")"
  done
  echo "$(basename "$a")：$(du -sh "$a" | cut -f1)"
done

# ---------------- 5. iOS 未签名 IPA ----------------
if [ "$IOS" = 1 ]; then
  step "构建 iOS（未签名）"
  [ -d control/apple/LimonKit/Vendor/LimonCore.xcframework/ios-arm64 ] || { echo "内核没有 iOS 切片（scripts/build-ffi-apple.sh --ios）" >&2; exit 1; }
  cp "$RENDERER" control/ios/App/Resources/renderer.html
  DD="$WORK/ios-dd.noindex"
  LOG="$WORK/ios-build.log"
  if ! xcodebuild -project control/ios/Limon.xcodeproj -scheme Limon -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
      -derivedDataPath "$DD" -skipPackagePluginValidation \
      MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= build >"$LOG" 2>&1; then
    grep -E "error:" "$LOG" | head -40 >&2
    echo "iOS 构建失败（完整日志 ${LOG}）" >&2
    exit 1
  fi
  IOS_APP="$DD/Build/Products/Release-iphoneos/Limon.app"
  TMP="$WORK/ipa"
  rm -rf "$TMP" && mkdir -p "$TMP/Payload"
  cp -R "$IOS_APP" "$TMP/Payload/"
  IPA="$OUT/limon-control-$VERSION-ios.ipa"
  rm -f "$IPA"
  (cd "$TMP" && zip -qry "$IPA" Payload)
  rm -rf "$TMP"
  echo "Limon.app（iOS）：$(lipo -archs "$IOS_APP/Limon") $(du -sh "$IOS_APP" | cut -f1)"
fi

step "完成"
ls -lh "$OUT" | grep -E "limon-control-$VERSION|Limon-(Worker|Server)-$VERSION" || true
