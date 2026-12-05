#!/usr/bin/env bash
# 扫描入库文件里的密钥（docs/security.md 6）。CI 与提交前都跑。
set -euo pipefail
cd "$(dirname "$0")/.."
bad=0
files=$(git ls-files)
if echo "$files" | grep -E '(^|/)\.secrets/|\.(jks|keystore|p12|pfx|pem|key)$|signing\.local\.json$' ; then
  echo "上面这些文件不应入库"; bad=1
fi
if git grep -nE -- '-----BEGIN [A-Z ]*PRIVATE KEY-----|sk-[A-Za-z0-9]{32,}|ghp_[A-Za-z0-9]{30,}|AKIA[0-9A-Z]{16}' -- . ':!scripts/check-secrets.sh' ':!*.lock' ':!**/package-lock.json'; then
  echo "上面这些行像是密钥"; bad=1
fi
[ $bad = 0 ] && echo "没有发现密钥"
exit $bad
