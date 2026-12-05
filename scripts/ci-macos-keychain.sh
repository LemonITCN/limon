#!/usr/bin/env bash
# CI：把 macOS 代码签名证书导入临时钥匙串（LIMON_MACOS_CERT_P12 为 base64）。
set -euo pipefail
: "${LIMON_MACOS_CERT_P12:?缺少 LIMON_MACOS_CERT_P12}"
: "${LIMON_MACOS_CERT_PASSWORD:?缺少 LIMON_MACOS_CERT_PASSWORD}"
KC="$RUNNER_TEMP/limon-signing.keychain-db"
KP="$(openssl rand -hex 16)"
P12="$RUNNER_TEMP/limon.p12"
echo "$LIMON_MACOS_CERT_P12" | base64 --decode > "$P12"
security create-keychain -p "$KP" "$KC"
security set-keychain-settings -lut 21600 "$KC"
security unlock-keychain -p "$KP" "$KC"
security import "$P12" -k "$KC" -P "$LIMON_MACOS_CERT_PASSWORD" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$KP" "$KC" >/dev/null
security list-keychains -d user -s "$KC" $(security list-keychains -d user | tr -d '"')
rm -f "$P12"
# 核对证书指纹（docs/signing.md）
FP="$(security find-certificate -c "$LIMON_MACOS_SIGN_IDENTITY" -Z "$KC" | sed -n 's/^SHA-256 hash: //p' | tr -d ' ')"
[ "$FP" = "070B47A1F97FF756E8ECE41C64F0D8BADD467688A7DC455D15152CA2042FC122" ] || { echo "macOS 签名证书指纹与登记的不一致：$FP"; exit 1; }
echo "已导入签名证书"
