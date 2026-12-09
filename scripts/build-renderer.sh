#!/usr/bin/env bash
# 构建对话渲染器（control/shared/renderer），产物 control/shared/renderer/dist/renderer.html。
# 网页聊天（server/web/scripts/copy-renderer.mjs）构建前复制它（docs/renderer.md）。客户端已改 Flutter，不再用它。
set -euo pipefail
cd "$(dirname "$0")/../control/shared/renderer"
if [ ! -d node_modules ] || [ package.json -nt node_modules ]; then
  npm ci --no-audit --no-fund 2>/dev/null || npm install --no-audit --no-fund
fi
npx vite build >/dev/null
cp dist/index.html dist/renderer.html
echo "control/shared/renderer/dist/renderer.html"
