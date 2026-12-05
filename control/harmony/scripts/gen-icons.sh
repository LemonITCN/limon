#!/bin/bash
# 由 assets/brand/limon-foreground.svg 生成鸿蒙分层图标（前景 + #1F2328 背景，各 1024×1024）与启动页图标。
# 改图标只改 scripts/brand/gen-brand.py（仓库根），再跑本脚本。需要 rsvg-convert 与 ImageMagick（brew install librsvg imagemagick）。
#   scripts/gen-icons.sh
set -euo pipefail
cd "$(dirname "$0")/.."
SVG=../../assets/brand/limon-foreground.svg
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# 前景缩到 76% 居中：分层图标会被系统裁成圆角方形 / 圆形，外圈留出安全边距
rsvg-convert -w 778 -h 778 "$SVG" -o "$TMP/fg.png"
for dir in AppScope/resources/base/media entry/src/main/resources/base/media; do
  mkdir -p "$dir"
  magick -size 1024x1024 xc:none "$TMP/fg.png" -gravity center -composite "$dir/foreground.png"
  magick -size 1024x1024 xc:'#1F2328' "$dir/background.png"
  cat > "$dir/layered_image.json" <<'JSON'
{
  "layered-image": {
    "background": "$media:background",
    "foreground": "$media:foreground"
  }
}
JSON
done
# 启动页图标（合成的单层图，圆角方形）
magick -size 1024x1024 xc:'#1F2328' "$TMP/fg.png" -gravity center -composite \
  \( -size 1024x1024 xc:none -fill white -draw 'roundrectangle 0,0 1023,1023 230,230' \) -compose DstIn -composite \
  -resize 288x288 entry/src/main/resources/base/media/startIcon.png
ls -la AppScope/resources/base/media entry/src/main/resources/base/media
