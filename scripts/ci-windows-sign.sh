#!/usr/bin/env bash
# CI：用 Windows 代码签名证书给文件签名（LIMON_WINDOWS_CERT_PFX 为 base64）。
#   scripts/ci-windows-sign.sh <文件>...
set -euo pipefail
: "${LIMON_WINDOWS_CERT_PFX:?缺少 LIMON_WINDOWS_CERT_PFX}"
: "${LIMON_WINDOWS_CERT_PASSWORD:?缺少 LIMON_WINDOWS_CERT_PASSWORD}"
PFX="${RUNNER_TEMP:-/tmp}/limon.pfx"
echo "$LIMON_WINDOWS_CERT_PFX" | base64 --decode > "$PFX"
# 核对证书指纹（docs/signing.md）
FP="$(powershell -NoProfile -Command "\$c = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2('$(cygpath -w "$PFX")', '$LIMON_WINDOWS_CERT_PASSWORD'); [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash(\$c.RawData)).Replace('-','')" | tr -d '\r')"
[ "$FP" = "D0B0F6A2F56B70366F3E8EF799E83AEC3C63946C1898701B1E56DE0D1A1CEF5F" ] || { echo "Windows 签名证书指纹与登记的不一致：$FP"; rm -f "$PFX"; exit 1; }
SIGNTOOL="$(ls "/c/Program Files (x86)/Windows Kits/10/bin/"*/x64/signtool.exe | sort -V | tail -1)"
for f in "$@"; do
  "$SIGNTOOL" sign //fd SHA256 //f "$(cygpath -w "$PFX")" //p "$LIMON_WINDOWS_CERT_PASSWORD" //tr http://timestamp.digicert.com //td SHA256 "$(cygpath -w "$f")" \
    || "$SIGNTOOL" sign //fd SHA256 //f "$(cygpath -w "$PFX")" //p "$LIMON_WINDOWS_CERT_PASSWORD" "$(cygpath -w "$f")"
done
rm -f "$PFX"
