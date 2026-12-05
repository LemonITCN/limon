#!/usr/bin/env bash
# 安卓客户端 Limon（control/android）打包：渲染器 → 内核（三个 ABI）+ uniffi 绑定 → APK。
#
#   scripts/build-android.sh            发布包（正式签名，缺签名环境变量直接失败）
#   scripts/build-android.sh --debug    调试包（调试签名）
#
# 环境变量：
#   LIMON_VERSION        版本号（默认 0.1.0），写进 versionName 与内核
#   LIMON_VERSION_CODE   versionCode（默认 1；每次发布要递增，否则手机不能覆盖安装）
#   发布包签名（永不更换）：LIMON_ANDROID_KEYSTORE（文件路径）或 LIMON_ANDROID_KEYSTORE_BASE64，
#     LIMON_ANDROID_KEYSTORE_PASSWORD、LIMON_ANDROID_KEY_ALIAS、LIMON_ANDROID_KEY_PASSWORD
#   LIMON_ANDROID_CERT_SHA256  可选：签名证书 SHA-256 指纹（64 位十六进制，可带冒号），给了就核对
#   ANDROID_HOME / ANDROID_SDK_ROOT  安卓 SDK（或 control/android/local.properties 里的 sdk.dir）
# 需要：JDK 17+、Android SDK（platform 36、build-tools）、NDK 28.2.13676358、Rust 及
#   aarch64-linux-android、armv7-linux-androideabi、x86_64-linux-android 三个 target、Node 20+（渲染器）。
# 产物：out/limon-control-<版本>-android.apk（调试包为 …-android-debug.apk）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/control/android"
MODE=release
for a in "$@"; do
  case "$a" in
    --debug) MODE=debug ;;
    *) echo "不认识的参数：$a" >&2; exit 2 ;;
  esac
done

V="${LIMON_VERSION:-0.1.0}"
V="${V#v}"
export LIMON_VERSION="$V"
export LIMON_VERSION_CODE="${LIMON_VERSION_CODE:-1}"

# 安卓 SDK
if [ ! -f "$APP/local.properties" ]; then
  SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
  [ -z "$SDK" ] && [ -d "$HOME/Library/Android/sdk" ] && SDK="$HOME/Library/Android/sdk"
  [ -z "$SDK" ] && { echo "找不到安卓 SDK：设置 ANDROID_HOME 或在 control/android/local.properties 写 sdk.dir" >&2; exit 1; }
  echo "sdk.dir=$SDK" >"$APP/local.properties"
fi

# 发布包先检查签名环境变量（Gradle 里也会检查，这里早点失败）
if [ "$MODE" = release ]; then
  miss=()
  [ -z "${LIMON_ANDROID_KEYSTORE:-}" ] && [ -z "${LIMON_ANDROID_KEYSTORE_BASE64:-}" ] && miss+=("LIMON_ANDROID_KEYSTORE 或 LIMON_ANDROID_KEYSTORE_BASE64")
  [ -z "${LIMON_ANDROID_KEYSTORE_PASSWORD:-}" ] && miss+=(LIMON_ANDROID_KEYSTORE_PASSWORD)
  [ -z "${LIMON_ANDROID_KEY_ALIAS:-}" ] && miss+=(LIMON_ANDROID_KEY_ALIAS)
  [ -z "${LIMON_ANDROID_KEY_PASSWORD:-}" ] && miss+=(LIMON_ANDROID_KEY_PASSWORD)
  if [ ${#miss[@]} -gt 0 ]; then
    echo "发布包必须用正式签名（不会退回调试签名），缺少：${miss[*]}" >&2
    echo "只想出调试包：scripts/build-android.sh --debug" >&2
    exit 1
  fi
fi

# 1. 渲染器
"$ROOT/scripts/build-renderer.sh" >/dev/null
mkdir -p "$APP/app/src/main/assets"
cp "$ROOT/control/shared/renderer/dist/renderer.html" "$APP/app/src/main/assets/renderer.html"
echo "渲染器：app/src/main/assets/renderer.html"

# 2~3. 内核（三个 ABI）+ uniffi 绑定 + APK。内核与绑定由 Gradle 任务完成（app/build.gradle.kts：
#      buildRustCore_* → copyRustCore，buildUniffiBindgen + buildHostCoreLib → generateUniffiKotlin），这里显式列出便于看日志
TASK=assembleRelease
[ "$MODE" = debug ] && TASK=assembleDebug
"$APP/scripts/gradle-serial.sh" --no-daemon --console=plain \
  :app:copyRustCore :app:generateUniffiKotlin ":app:$TASK"

APK="$APP/app/build/outputs/apk/$MODE/app-$MODE.apk"
[ -f "$APK" ] || { echo "没有找到 $APK" >&2; exit 1; }

# 4. 核对：三个 ABI 的内核与渲染器都在包里
LIST="$(unzip -l "$APK")"
for f in lib/arm64-v8a/liblimon_client.so lib/armeabi-v7a/liblimon_client.so lib/x86_64/liblimon_client.so assets/renderer.html; do
  grep -qF "$f" <<<"$LIST" || { echo "安装包里缺 $f" >&2; exit 1; }
done

# 5. 核对签名
SDK_DIR="$(sed -n 's/^sdk.dir=//p' "$APP/local.properties" | head -1)"
APKSIGNER="$(ls -d "$SDK_DIR"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1 || true)"
if [ -n "$APKSIGNER" ]; then
  CERTS="$("$APKSIGNER" verify --print-certs "$APK")"
  FP="$(sed -n 's/.*certificate SHA-256 digest: //p' <<<"$CERTS" | head -1)"
  echo "签名证书 SHA-256：$FP"
  if [ "$MODE" = release ]; then
    if grep -q "CN=Android Debug" <<<"$CERTS"; then echo "发布包是调试签名，拒绝" >&2; exit 1; fi
    if [ -n "${LIMON_ANDROID_CERT_SHA256:-}" ]; then
      want="$(printf '%s' "$LIMON_ANDROID_CERT_SHA256" | tr -d ': ' | tr 'A-F' 'a-f')"
      [ "$FP" = "$want" ] || { echo "签名证书指纹不对：${FP}，应为 $want" >&2; exit 1; }
      echo "签名证书指纹核对通过"
    fi
  fi
else
  echo "没找到 apksigner，跳过签名核对" >&2
fi

mkdir -p "$ROOT/out"
OUT="$ROOT/out/limon-control-$V-android.apk"
[ "$MODE" = debug ] && OUT="$ROOT/out/limon-control-$V-android-debug.apk"
cp "$APK" "$OUT"
echo "$OUT"
