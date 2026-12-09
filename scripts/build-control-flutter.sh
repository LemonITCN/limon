#!/usr/bin/env bash
# Limon 客户端（control，Flutter 工程 control/flutter）各端打包，产物文件名见 docs/release.md：
#
#   scripts/build-control-flutter.sh macos     out/limon-control-<v>-macos-universal.zip   Limon.app（arm64 + x86_64，代码签名）
#   scripts/build-control-flutter.sh ios       out/limon-control-<v>-ios.ipa              未签名
#   scripts/build-control-flutter.sh windows   out/limon-control-<v>-windows-x86_64.zip   Limon\Limon.exe …（有证书时代码签名）
#   scripts/build-control-flutter.sh linux     out/limon-control-<v>-linux-<arch>.deb 与 .tar.gz
#   scripts/build-control-flutter.sh android   out/limon-control-<v>-android.apk          正式签名（缺签名直接失败）
#   scripts/build-control-flutter.sh ohos [debug|release]
#                                              out/limon-control-<v>-harmony.hap          鸿蒙（本机打，CI 没有华为签名；见 build_ohos 的说明）
#
# 环境变量：
#   LIMON_VERSION        版本号 0.1.<n>（默认 Cargo.toml 的 workspace 版本），写进 --build-name
#   LIMON_BUILD_NUMBER   构建号（整数，写进 --build-number：安卓 versionCode、Apple CFBundleVersion、Windows 文件版本第四段）。
#                        CI 用 GitHub Actions 的运行序号（与旧客户端的 versionCode 同一序列，只增不减）；
#                        默认取版本号最后一段。旧变量名 LIMON_VERSION_CODE 也认。
#   FLUTTER              flutter 命令（默认 PATH 里的）
#   macOS 签名：LIMON_MACOS_SIGN_IDENTITY（证书在钥匙串里，CI 先跑 scripts/ci-macos-keychain.sh）；没有时临时签名（ad-hoc），只能本机试用
#   Windows 签名：LIMON_WINDOWS_CERT_PFX（PFX 的 base64）与 LIMON_WINDOWS_CERT_PASSWORD；SIGNTOOL 指定 signtool.exe
#   安卓签名（永不更换，docs/signing.md）：LIMON_ANDROID_KEYSTORE（文件）或 LIMON_ANDROID_KEYSTORE_BASE64，
#     LIMON_ANDROID_KEYSTORE_PASSWORD、LIMON_ANDROID_KEY_ALIAS、LIMON_ANDROID_KEY_PASSWORD；
#     LIMON_ANDROID_CERT_SHA256 给了就核对签名证书指纹
#
# 本机多个会话同时编 control/flutter 时，flutter build 要串行（会争 build/ 与 .dart_tool/），安卓的 Gradle 也不要并行跑。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/control/flutter"
OUT="$ROOT/out"
PLATFORM="${1:-}"
FLUTTER="${FLUTTER:-flutter}"

V="${LIMON_VERSION:-$(sed -n '/^\[workspace.package\]/,/^\[/s/^version *= *"\(.*\)"/\1/p' "$ROOT/Cargo.toml" | head -1)}"
V="${V#v}"
[ -n "$V" ] || { echo "取不到版本号" >&2; exit 1; }
N="${LIMON_BUILD_NUMBER:-${LIMON_VERSION_CODE:-}}"
if [ -z "$N" ]; then
  N="${V##*.}"
  N="${N%%[!0-9]*}"
  [ -n "$N" ] || N=1
fi
case "$N" in *[!0-9]*) echo "构建号必须是整数：$N" >&2; exit 1 ;; esac
# --build-name 只用数字部分（Apple 的 CFBundleShortVersionString 只能是数字；CI 的非发布构建是 0.1.0-ci.<n>），文件名用完整版本号
VERSION_ARGS=(--build-name="${V%%-*}" --build-number="$N")

step() { echo; echo "==> $*"; }
mkdir -p "$OUT"
cd "$APP"

build_macos() {
  local id="${LIMON_MACOS_SIGN_IDENTITY:-}"
  echo "Limon macOS ${V}（构建 ${N}），签名：${id:-临时签名}"
  step "flutter build macos"
  "$FLUTTER" build macos --release "${VERSION_ARGS[@]}"
  local app="$APP/build/macos/Build/Products/Release/Limon.app"
  [ -d "$app" ] || { echo "没有找到 $app" >&2; exit 1; }
  local archs
  archs="$(lipo -archs "$app/Contents/MacOS/Limon")"
  case "$archs" in *arm64*x86_64* | *x86_64*arm64*) ;; *) echo "Limon 不是通用二进制：$archs" >&2; exit 1 ;; esac

  step "代码签名"
  # 先签内嵌的框架与动态库（由里到外），再签 App；同一身份、hardened runtime，系统授权升级后保留（docs/spec.md 11）
  local sid="${id:--}" f
  while IFS= read -r -d '' f; do
    codesign --force --options runtime --timestamp=none --sign "$sid" "$f"
  done < <(find "$app/Contents/Frameworks" -depth \( -name '*.framework' -o -name '*.dylib' \) -print0 2>/dev/null)
  codesign --force --options runtime --timestamp=none --entitlements "$APP/macos/Runner/Release.entitlements" --sign "$sid" "$app"
  codesign --verify --deep --strict "$app"
  codesign -dvv "$app" 2>&1 | grep -E "^(Identifier|Authority|Signature|Runtime|TeamIdentifier)" || true
  # 构建目录里的副本不登记到启动服务（避免系统里出现多份同名应用）
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" >/dev/null 2>&1 || true

  step "打包"
  local zip="$OUT/limon-control-$V-macos-universal.zip"
  rm -f "$zip"
  (cd "$(dirname "$app")" && ditto -c -k --sequesterRsrc --keepParent "Limon.app" "$zip")
  echo "Limon.app：${archs}，$(du -sh "$app" | cut -f1)"
  echo "$zip"
}

build_ios() {
  echo "Limon iOS ${V}（构建 ${N}），未签名"
  step "flutter build ios"
  "$FLUTTER" build ios --release --no-codesign "${VERSION_ARGS[@]}"
  local app="$APP/build/ios/iphoneos/Runner.app"
  [ -d "$app" ] || { echo "没有找到 $app" >&2; exit 1; }
  step "打包 IPA"
  local tmp ipa="$OUT/limon-control-$V-ios.ipa"
  tmp="$(mktemp -d)"
  mkdir -p "$tmp/Payload"
  cp -R "$app" "$tmp/Payload/"
  rm -f "$ipa"
  (cd "$tmp" && zip -qry "$ipa" Payload)
  rm -rf "$tmp"
  echo "$ipa"
}

build_windows() {
  echo "Limon Windows ${V}（构建 ${N}）"
  winpath() { if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else echo "$1"; fi; }
  step "flutter build windows"
  "$FLUTTER" build windows --release "${VERSION_ARGS[@]}"
  local src="$APP/build/windows/x64/runner/Release"
  [ -f "$src/Limon.exe" ] || { echo "没有找到 $src/Limon.exe" >&2; exit 1; }
  local work="$ROOT/target/control-windows"
  rm -rf "$work" && mkdir -p "$work/Limon"
  cp -R "$src/." "$work/Limon/"
  cp "$ROOT/LICENSE" "$work/Limon/LICENSE.txt"

  if [ -n "${LIMON_WINDOWS_CERT_PFX:-}" ] && [ -n "${LIMON_WINDOWS_CERT_PASSWORD:-}" ]; then
    step "代码签名"
    local signtool="${SIGNTOOL:-}"
    [ -n "$signtool" ] || signtool="$(ls -d "/c/Program Files (x86)/Windows Kits/10/bin/"10.*/x64/signtool.exe 2>/dev/null | sort -V | tail -1 || true)"
    [ -n "$signtool" ] && [ -f "$signtool" ] || { echo "设置了签名证书但找不到 signtool.exe（装 Windows SDK，或用 SIGNTOOL 指定）" >&2; exit 1; }
    local pfx
    pfx="$(mktemp -d)/limon-sign.pfx"
    printf '%s' "$LIMON_WINDOWS_CERT_PFX" | base64 -d > "$pfx"
    # 只签还没有有效签名的文件（第三方库保留原厂签名）；Git Bash 会改写 /fd 这类参数，调用 signtool 时关掉路径转换
    local f
    while IFS= read -r -d '' f; do
      if MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "$signtool" verify /pa /q "$(winpath "$f")" >/dev/null 2>&1; then
        echo "已有签名，跳过：${f#$work/}"
        continue
      fi
      echo "签名：${f#$work/}"
      MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "$signtool" sign /f "$(winpath "$pfx")" /p "$LIMON_WINDOWS_CERT_PASSWORD" /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 /q "$(winpath "$f")" \
        || MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' "$signtool" sign /f "$(winpath "$pfx")" /p "$LIMON_WINDOWS_CERT_PASSWORD" /fd SHA256 /q "$(winpath "$f")"
    done < <(find "$work/Limon" -type f \( -name '*.exe' -o -name '*.dll' \) -print0)
    rm -f "$pfx"
  else
    echo "提示：没有设置 LIMON_WINDOWS_CERT_PFX / LIMON_WINDOWS_CERT_PASSWORD，跳过代码签名"
  fi

  step "打包"
  # 压缩包里是 Limon 文件夹（旧客户端的自动更新找含 Limon.exe 的目录整个复制过去，新旧都能接上）
  local zip="$OUT/limon-control-$V-windows-x86_64.zip"
  rm -f "$zip"
  if command -v powershell.exe >/dev/null 2>&1; then
    powershell.exe -NoProfile -NonInteractive -Command "Compress-Archive -Path '$(winpath "$work/Limon")' -DestinationPath '$(winpath "$zip")' -Force"
  else
    (cd "$work" && zip -qr -X "$zip" Limon)
  fi
  ls -l "$work/Limon"
  echo "$zip"
}

build_linux() {
  local deb_arch arch flarch
  deb_arch="$(dpkg --print-architecture)"
  case "$deb_arch" in
    amd64) arch=x86_64; flarch=x64 ;;
    arm64) arch=aarch64; flarch=arm64 ;;
    *) echo "不支持的架构：$deb_arch" >&2; exit 1 ;;
  esac
  echo "Limon Linux ${V}（构建 ${N}，${arch}）"
  step "flutter build linux"
  "$FLUTTER" build linux --release "${VERSION_ARGS[@]}"
  local bundle="$APP/build/linux/$flarch/release/bundle"
  [ -x "$bundle/limon" ] || { echo "没有找到 $bundle/limon" >&2; exit 1; }

  step "打包 deb"
  local work
  work="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$work'" EXIT
  local r="$work/deb"
  # 程序整个 bundle（limon、lib/、data/ 要在一起）装在 /usr/lib/limon，/usr/bin/limon 链接过去；
  # 检查更新按 /usr/lib/limon 判断是 deb 安装（lib/platform/update_install.dart）
  mkdir -p "$r/DEBIAN" "$r/usr/lib/limon" "$r/usr/bin"
  cp -R "$bundle/." "$r/usr/lib/limon/"
  ln -s ../lib/limon/limon "$r/usr/bin/limon"
  install -Dm644 "$APP/linux/packaging/cn.lemonit.limon.desktop" "$r/usr/share/applications/cn.lemonit.limon.desktop"
  install -Dm644 "$APP/linux/packaging/cn.lemonit.limon.metainfo.xml" "$r/usr/share/metainfo/cn.lemonit.limon.metainfo.xml"
  install -Dm644 "$ROOT/LICENSE" "$r/usr/share/doc/limon/copyright"
  local s
  for s in 16 32 48 64 128 256 512; do
    install -Dm644 "$ROOT/assets/brand/limon-$s.png" "$r/usr/share/icons/hicolor/${s}x${s}/apps/cn.lemonit.limon.png"
  done
  install -Dm644 "$ROOT/assets/brand/limon.svg" "$r/usr/share/icons/hicolor/scalable/apps/cn.lemonit.limon.svg"

  # 用 dpkg-shlibdeps 算出依赖的系统库包（包里自带的 lib/*.so 不算）
  local sd="$work/shlib" deps args=()
  mkdir -p "$sd/debian"
  printf 'Source: limon\n\nPackage: limon\nArchitecture: any\n' > "$sd/debian/control"
  args+=("-e$r/usr/lib/limon/limon")
  for f in "$r"/usr/lib/limon/lib/*.so; do args+=("-e$f"); done
  deps="$(cd "$sd" && dpkg-shlibdeps -O --ignore-missing-info "-l$r/usr/lib/limon/lib" "${args[@]}" 2>/dev/null | sed -n 's/^shlibs:Depends=//p')"
  [ -n "$deps" ] || deps="libgtk-3-0, libsecret-1-0"
  # 视频播放（media_kit）运行时加载系统的 libmpv
  deps="$deps, libmpv2 | libmpv1"
  local size
  size="$(du -sk --exclude=DEBIAN "$r" | cut -f1)"
  cat > "$r/DEBIAN/control" <<EOF
Package: limon
Version: $V
Section: net
Priority: optional
Architecture: $deb_arch
Maintainer: LemonITCN <lemonitcn@users.noreply.github.com>
Installed-Size: $size
Homepage: https://github.com/LemonITCN/limon
Depends: $deps
Recommends: gnome-keyring | kwalletmanager | keepassxc
Description: Limon：可以私有部署的 AI 管家（客户端）
EOF
  cat > "$r/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ]; then
  command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
  command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database -q /usr/share/applications || true
fi
exit 0
EOF
  sed 's/"\$1" = "configure"/"$1" = "remove" ] || [ "$1" = "purge"/' "$r/DEBIAN/postinst" > "$r/DEBIAN/postrm"
  chmod 755 "$r/DEBIAN/postinst" "$r/DEBIAN/postrm"
  local deb="$OUT/limon-control-$V-linux-$arch.deb"
  dpkg-deb --build --root-owner-group -Zxz "$r" "$deb" >/dev/null
  echo "依赖：$deps"
  echo "$deb"

  step "打包免安装压缩包"
  # 解开后是 limon 文件夹，直接运行 limon/limon；检查更新时整个文件夹替换
  local t="$work/tar/limon"
  mkdir -p "$t"
  cp -R "$bundle/." "$t/"
  cp "$ROOT/LICENSE" "$t/LICENSE"
  cp "$APP/linux/packaging/cn.lemonit.limon.desktop" "$t/"
  cp "$ROOT/assets/brand/limon-256.png" "$t/cn.lemonit.limon.png"
  local tgz="$OUT/limon-control-$V-linux-$arch.tar.gz"
  tar -C "$work/tar" -czf "$tgz" --owner=0 --group=0 limon
  echo "$tgz"
}

build_android() {
  echo "Limon 安卓 ${V}（versionCode ${N}）"
  # 先检查签名环境变量（Gradle 里也会检查，这里早点失败）
  local miss=()
  [ -z "${LIMON_ANDROID_KEYSTORE:-}" ] && [ -z "${LIMON_ANDROID_KEYSTORE_BASE64:-}" ] && miss+=("LIMON_ANDROID_KEYSTORE 或 LIMON_ANDROID_KEYSTORE_BASE64")
  [ -z "${LIMON_ANDROID_KEYSTORE_PASSWORD:-}" ] && miss+=(LIMON_ANDROID_KEYSTORE_PASSWORD)
  [ -z "${LIMON_ANDROID_KEY_ALIAS:-}" ] && miss+=(LIMON_ANDROID_KEY_ALIAS)
  [ -z "${LIMON_ANDROID_KEY_PASSWORD:-}" ] && miss+=(LIMON_ANDROID_KEY_PASSWORD)
  if [ ${#miss[@]} -gt 0 ]; then
    echo "发布包必须用正式签名（不会退回调试签名，也不会生成新密钥），缺少：${miss[*]}" >&2
    exit 1
  fi
  step "flutter build apk"
  "$FLUTTER" build apk --release "${VERSION_ARGS[@]}"
  local apk="$APP/build/app/outputs/flutter-apk/app-release.apk"
  [ -f "$apk" ] || { echo "没有找到 $apk" >&2; exit 1; }

  step "核对签名"
  local sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
  [ -n "$sdk" ] || sdk="$(sed -n 's/^sdk.dir=//p' "$APP/android/local.properties" 2>/dev/null | head -1)"
  local apksigner
  apksigner="$(ls -d "$sdk"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1 || true)"
  if [ -n "$apksigner" ]; then
    local certs fp
    certs="$("$apksigner" verify --print-certs "$apk")"
    fp="$(sed -n 's/.*certificate SHA-256 digest: //p' <<<"$certs" | head -1)"
    echo "签名证书 SHA-256：$fp"
    if grep -q "CN=Android Debug" <<<"$certs"; then echo "发布包是调试签名，拒绝" >&2; exit 1; fi
    if [ -n "${LIMON_ANDROID_CERT_SHA256:-}" ]; then
      local want
      want="$(printf '%s' "$LIMON_ANDROID_CERT_SHA256" | tr -d ': ' | tr 'A-F' 'a-f')"
      [ "$fp" = "$want" ] || { echo "签名证书指纹不对：${fp}，应为 $want" >&2; exit 1; }
      echo "签名证书指纹核对通过"
    fi
  else
    echo "没找到 apksigner，跳过签名核对" >&2
  fi
  local dest="$OUT/limon-control-$V-android.apk"
  cp "$apk" "$dest"
  echo "$dest"
}

# 鸿蒙：OpenHarmony 社区的 Flutter 分支（不放进 PATH，只在这里用）+ DevEco Studio 的 SDK / hvigor / ohpm。
# 主工程用的是官方 Flutter，鸿蒙分支的 Dart 版本、material_ui 等依赖不同：在 target/control-ohos 暂存一份工程副本，
# 合并 control/flutter/ohos/pubspec_overlay.yaml 后在副本里编，主工程的 pubspec.lock / .dart_tool / build 不受影响。
#   FLUTTER_OHOS              鸿蒙分支的 flutter（默认 ~/development/flutter_ohos/bin/flutter，tag 3.50.0+ohos-0.0.1-pre）
#   DEVECO_HOME               DevEco Studio 的 Contents（默认 /Applications/DevEco-Studio.app/Contents）
#   LIMON_OHOS_PACKAGES       社区 flutter_packages 鸿蒙分支的本地副本（默认 ~/development/flutter_ohos_packages，没有就浅克隆）
#   LIMON_OHOS_INAPPWEBVIEW   社区 flutter_inappwebview 鸿蒙分支的本地副本（默认 ~/development/flutter_ohos_inappwebview）
#   签名：control/flutter/ohos/signing.local.json 或 LIMON_OHOS_SIGNING 指向的同格式文件（AppGallery Connect 给 cn.lemonit.limon
#     颁发的证书，格式见 control/flutter/ohos/hvigorfile.ts）；没有时出未签名 HAP（-unsigned 后缀，只能检查编译，不能装机）。
build_ohos() {
  local mode="${2:-release}"
  case "$mode" in debug | release) ;; *) echo "鸿蒙构建模式只能是 debug 或 release：$mode" >&2; exit 2 ;; esac
  local flutter="${FLUTTER_OHOS:-$HOME/development/flutter_ohos/bin/flutter}"
  [ -x "$flutter" ] || { echo "没有鸿蒙分支的 Flutter：${flutter}（git clone https://gitcode.com/openharmony-tpc/flutter_flutter.git -b 3.50.0+ohos-0.0.1-pre）" >&2; exit 1; }
  local deveco="${DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}"
  [ -d "$deveco/sdk" ] || { echo "没有 DevEco Studio：$deveco" >&2; exit 1; }
  export DEVECO_SDK_HOME="${DEVECO_SDK_HOME:-$deveco/sdk}"
  export NODE_HOME="${NODE_HOME:-$deveco/tools/node}"
  export PATH="$deveco/tools/ohpm/bin:$deveco/tools/hvigor/bin:$NODE_HOME/bin:$PATH"
  # 官方插件与引擎产物：国内镜像；鸿蒙引擎产物从华为云下载（工具里写死的地址）
  export PUB_HOSTED_URL="${PUB_HOSTED_URL:-https://pub.flutter-io.cn}"
  export FLUTTER_STORAGE_BASE_URL="${FLUTTER_STORAGE_BASE_URL:-https://storage.flutter-io.cn}"

  local pkgs="${LIMON_OHOS_PACKAGES:-$HOME/development/flutter_ohos_packages}"
  local iawv="${LIMON_OHOS_INAPPWEBVIEW:-$HOME/development/flutter_ohos_inappwebview}"
  ohos_clone() {
    [ -d "$3/.git" ] && return 0
    step "下载社区鸿蒙插件 $1（$2）"
    # 仓库里的示例视频走 Git LFS：跳过
    GIT_LFS_SKIP_SMUDGE=1 git -c filter.lfs.smudge= -c filter.lfs.process= -c filter.lfs.required=false \
      clone --depth 1 --branch "$2" "https://gitcode.com/CPF-Flutter/$1.git" "$3"
  }
  ohos_clone flutter_packages oh-3.47.7-dev "$pkgs"
  ohos_clone flutter_inappwebview br_v6.1.5_ohos "$iawv"

  echo "Limon 鸿蒙 ${V}（构建 ${N}，${mode}）"
  step "暂存工程副本"
  local stage="$ROOT/target/control-ohos"
  mkdir -p "$stage"
  # 平台目录里只要 ohos；ohos 下的依赖与构建产物留在副本里（增量）
  rsync -a --delete \
    --exclude '/build/' --exclude '/.dart_tool/' --exclude '/pubspec.lock' --exclude '/.flutter-plugins*' \
    --exclude '/android/' --exclude '/ios/' --exclude '/macos/' --exclude '/windows/' --exclude '/linux/' \
    --exclude '/test/' --exclude '/integration_test/' --exclude '*.iml' \
    --exclude '/ohos/oh_modules/' --exclude '/ohos/.hvigor/' --exclude '/ohos/build/' --exclude '/ohos/entry/build/' \
    --exclude '/ohos/entry/oh_modules/' --exclude '/ohos/har/' --exclude '/ohos/entry/libs/' --exclude '/ohos/local.properties' \
    --exclude '/ohos/oh-package-lock.json5' --exclude '/ohos/entry/oh-package-lock.json5' \
    --exclude '/ohos/entry/src/main/resources/rawfile/flutter_assets/' --exclude '/ohos/entry/src/main/ets/plugins/' \
    --exclude '/packages/*/.dart_tool/' --exclude '/packages/*/build/' --exclude '/packages/*/ohos/oh_modules/' --exclude '/packages/*/ohos/build/' \
    "$APP/" "$stage/"
  # 签名文件跟着本机 control/flutter/ohos 走（不入库）
  [ -f "$APP/ohos/signing.local.json" ] && cp "$APP/ohos/signing.local.json" "$stage/ohos/signing.local.json"
  [ -f "$APP/ohos/signing.local.json" ] || rm -f "$stage/ohos/signing.local.json"
  # 头一次用主工程的锁文件起步，版本尽量一致
  [ -f "$stage/pubspec.lock" ] || cp "$APP/pubspec.lock" "$stage/pubspec.lock"
  # 鸿蒙分支的 TargetPlatform 多一个 ohos：pub 上 switch 没写全的纯 Dart 包复制一份，按安卓处理（case android 后补 case ohos），
  # 覆盖成路径依赖（版本跟主工程的锁文件）
  local patched="$stage/.ohos_patched" pkg ver src extra=""
  rm -rf "$patched" && mkdir -p "$patched"
  for pkg in flutter_math_fork; do
    ver="$(sed -n "/^  $pkg:\$/,/^  [a-z]/s/^    version: \"\(.*\)\"/\1/p" "$APP/pubspec.lock" | head -1)"
    [ -n "$ver" ] || { echo "主工程锁文件里没有 $pkg" >&2; exit 1; }
    src="$(ls -d "${PUB_CACHE:-$HOME/.pub-cache}"/hosted/*/"$pkg-$ver" 2>/dev/null | head -1 || true)"
    if [ -z "$src" ]; then
      "$flutter" pub cache add "$pkg" --version "$ver" >/dev/null
      src="$(ls -d "${PUB_CACHE:-$HOME/.pub-cache}"/hosted/*/"$pkg-$ver" | head -1)"
    fi
    cp -R "$src" "$patched/$pkg"
    chmod -R u+w "$patched/$pkg"
    find "$patched/$pkg/lib" -name '*.dart' -exec perl -0pi -e 's/^([ \t]*)case TargetPlatform\.android:[ \t]*\n/$1case TargetPlatform.android:\n$1case TargetPlatform.ohos:\n/mg unless /TargetPlatform\.ohos/' {} +
    extra="$extra  $pkg:\n    path: $patched/$pkg\n"
  done
  # 社区 video_player_ohos 用了 API 23 的 AVPlayer.seekToDefaultPosition（本来就是可选调用）：改成动态调用，API 22 的 SDK 能编
  cp -R "$pkgs/packages/video_player/video_player_ohos" "$patched/video_player_ohos"
  perl -pi -e 's/this\.avPlayer\?\.seekToDefaultPosition\?\.\(\)/(this.avPlayer as ESObject)?.seekToDefaultPosition?.()/' \
    "$patched/video_player_ohos/ohos/src/main/ets/components/videoplayer/VideoPlayer.ets"
  OHOS_PACKAGES="$pkgs" OHOS_INAPPWEBVIEW="$iawv" OHOS_PATCHED="$patched" OHOS_EXTRA_OVERRIDES="$extra" python3 - "$stage/pubspec.yaml" "$APP/ohos/pubspec_overlay.yaml" "$stage"/packages/*/pubspec.yaml <<'PY'
import os, re, sys
pub_path, overlay_path = sys.argv[1], sys.argv[2]
# 鸿蒙分支的 Dart 是 3.14.0：自写包的 SDK 下限一起放宽
for p in sys.argv[3:]:
    t = open(p, encoding='utf-8').read()
    open(p, 'w', encoding='utf-8').write(re.sub(r'(?m)^(  sdk:\s*)\^3\.14\.\d+', r'\g<1>^3.14.0', t))
pub = open(pub_path, encoding='utf-8').read()
overlay = os.path.expandvars(open(overlay_path, encoding='utf-8').read())
# 拆出顶层段
def sections(text):
    out, cur = {}, None
    for line in text.splitlines():
        m = re.match(r'^([a-z_]+):\s*$', line)
        if m:
            cur = m.group(1); out[cur] = []
        elif cur and (line.startswith(' ') or not line.strip()) and not line.lstrip().startswith('#'):
            out[cur].append(line)
        elif not line.startswith(' ') and line.strip() and not line.startswith('#'):
            cur = None
    return {k: '\n'.join(v).rstrip() for k, v in out.items()}
ov = sections(overlay)
# 鸿蒙分支的 Dart 是 3.14.0：放宽 SDK 下限
pub = re.sub(r'(?m)^(  sdk:\s*)\^3\.14\.\d+', r'\g<1>^3.14.0', pub)
if ov.get('dependencies'):
    pub = re.sub(r'(?m)^dependencies:\s*\n', 'dependencies:\n' + ov['dependencies'] + '\n', pub, count=1)
extra = os.environ.get('OHOS_EXTRA_OVERRIDES', '').replace('\\n', '\n').rstrip()
if extra:
    ov['dependency_overrides'] = (ov.get('dependency_overrides', '') + '\n' + extra).strip('\n')
if ov.get('dependency_overrides'):
    if re.search(r'(?m)^dependency_overrides:', pub):
        pub = re.sub(r'(?m)^dependency_overrides:\s*\n', 'dependency_overrides:\n' + ov['dependency_overrides'] + '\n', pub, count=1)
    else:
        pub = pub.rstrip() + '\n\ndependency_overrides:\n' + ov['dependency_overrides'] + '\n'
open(pub_path, 'w', encoding='utf-8').write(pub)
PY

  step "鸿蒙引擎产物"
  # 先把各模式的引擎产物下全，再给嵌入层 HAR 打 API 22 编译补丁（control/flutter/ohos/patch_embedding.py 里有说明）
  "$flutter" precache --ohos
  python3 "$APP/ohos/patch_embedding.py" "$(dirname "$(dirname "$flutter")")"/bin/cache/artifacts/engine/ohos-*/flutter_embedding_*.har

  cd "$stage"
  step "flutter pub get（鸿蒙分支）"
  "$flutter" pub get
  step "flutter build hap --$mode"
  local sign=()
  [ -f "$stage/ohos/signing.local.json" ] || [ -n "${LIMON_OHOS_SIGNING:-}" ] || sign=(--no-codesign)
  "$flutter" build hap --"$mode" --target-platform ohos-arm64 "${sign[@]}" "${VERSION_ARGS[@]}"
  local hapdir="$stage/build/ohos/hap" hap=""
  hap="$(ls -t "$hapdir"/*-signed.hap 2>/dev/null | head -1 || true)"
  local suffix=""
  [ "$mode" = debug ] && suffix="-debug"
  if [ -z "$hap" ]; then
    hap="$(ls -t "$hapdir"/*.hap 2>/dev/null | head -1 || true)"
    [ -n "$hap" ] || { echo "没有找到 HAP（${hapdir}）" >&2; exit 1; }
    suffix="$suffix-unsigned"
    echo "没有签名文件（control/flutter/ohos/signing.local.json 或 LIMON_OHOS_SIGNING）：出的是未签名 HAP，不能装机。"
  fi
  local dest="$OUT/limon-control-$V-harmony$suffix.hap"
  cp "$hap" "$dest"
  ls -l "$dest"
  echo "$dest"
}

case "$PLATFORM" in
  macos) build_macos ;;
  ios) build_ios ;;
  windows) build_windows ;;
  linux) build_linux ;;
  android) build_android ;;
  ohos | harmony) build_ohos "$@" ;;
  *) echo "用法：scripts/build-control-flutter.sh macos|ios|windows|linux|android|ohos [debug|release]" >&2; exit 2 ;;
esac
