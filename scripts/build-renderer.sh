#!/usr/bin/env bash
# 构建对话渲染器（control/shared/renderer），产物 control/shared/renderer/dist/renderer.html。
# 各端的构建脚本先调它，再把 renderer.html 复制进自己的资源目录（docs/renderer.md）。
set -euo pipefail
cd "$(dirname "$0")/../control/shared/renderer"
if [ ! -d node_modules ] || [ package.json -nt node_modules ]; then
  npm ci --no-audit --no-fund 2>/dev/null || npm install --no-audit --no-fund
fi
npx vite build >/dev/null
cp dist/index.html dist/renderer.html
echo "control/shared/renderer/dist/renderer.html"
