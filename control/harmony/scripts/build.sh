#!/bin/bash
# 一键出包：Rust 内核适配层 → 对话渲染器 → 依赖 → HAP → out/。
#   scripts/build.sh [debug|release] [--skip-native]   默认 release
#
# 签名：HAP 要用华为 AppGallery Connect 给 cn.lemonit.limon 颁发的证书（发布证书 .cer + Profile .p7b + 密钥库 .p12）签名。
# 在 DevEco Studio 打开本目录，File > Project Structure > Project > Signing Configs 填好这三样（不要勾自动签名），
# 把它写进 build-profile.json5 的 signingConfigs[0] 里的 type 与 material 挪到本目录 signing.local.json（不入库）：
#   { "type": "HarmonyOS", "material": { "certpath": "…", "keyAlias": "…", "keyPassword": "…", "profile": "…",
#     "signAlg": "SHA256withECDSA", "storeFile": "…", "storePassword": "…" } }
# 再把 build-profile.json5 的 signingConfigs 恢复成 []。CI 可用环境变量 LIMON_OHOS_SIGNING 指向同格式文件。
# 没有签名文件时出未签名的 HAP（只能检查编译，不能装机）。
set -euo pipefail
cd "$(dirname "$0")/.."
MODE="${1:-release}"
SKIP_NATIVE=0
for a in "$@"; do [ "$a" = "--skip-native" ] && SKIP_NATIVE=1; done
source scripts/env.sh
export PATH="$NODE_HOME/bin:$PATH"

if [ "$SKIP_NATIVE" = 0 ] || [ ! -f entry/libs/arm64-v8a/liblimon.so ]; then
  echo "== 内核（Rust）"
  scripts/build-native.sh
fi
echo "== 对话渲染器"
if [ ! -f ../shared/renderer/dist/renderer.html ] || [ -n "$(find ../shared/renderer/src ../shared/renderer/package.json -newer ../shared/renderer/dist/renderer.html 2>/dev/null | head -1)" ]; then
  ../../scripts/build-renderer.sh
fi
mkdir -p entry/src/main/resources/rawfile
cp ../shared/renderer/dist/renderer.html entry/src/main/resources/rawfile/renderer.html
echo "== 内置浏览器注入脚本"
cp ../shared/browser/agent.js entry/src/main/resources/rawfile/browser-agent.js
echo "== 依赖"
"$OHPM" install >/dev/null
echo "== HAP（${MODE}）"
LOG="$(mktemp)"
set +e
node "$HVIGORW" --mode module -p module=entry@default -p product=default -p buildMode="$MODE" assembleHap --no-daemon >"$LOG" 2>&1
CODE=$?
set -e
sed 's/\x1b\[[0-9;]*m//g' "$LOG" | grep -E "ERROR|No signing|BUILD|At File|Error Message" || true
rm -f "$LOG"
[ "$CODE" = 0 ] || exit "$CODE"
VERSION=$(python3 -c "import re;print(re.search(r'\"versionName\":\s*\"([^\"]+)\"', open('AppScope/app.json5').read()).group(1))")
mkdir -p out
OUT=entry/build/default/outputs/default
if [ -f "$OUT/entry-default-signed.hap" ]; then
  cp "$OUT/entry-default-signed.hap" "out/Limon-harmony-$VERSION-$MODE.hap"
  ls -la "out/Limon-harmony-$VERSION-$MODE.hap"
else
  cp "$OUT/entry-default-unsigned.hap" "out/Limon-harmony-$VERSION-$MODE-unsigned.hap"
  ls -la "out/Limon-harmony-$VERSION-$MODE-unsigned.hap"
  echo "没有签名文件（signing.local.json 或 LIMON_OHOS_SIGNING）：出的是未签名 HAP，不能装机。"
fi
