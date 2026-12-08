#!/bin/bash
# 用 DevEco 自带的预览器（Previewer）给界面截图：构建预览包（临时把 preview/Gallery 加进 main_pages），
# 跑预览器显示 Gallery 页（示例数据，每 2.5 秒换一个场景（共 20 个）），把推来的每一帧存到输出目录。
#   scripts/preview.sh [phone|tablet] [输出目录]
# 预览器里没有内核与网页组件，对话区是空白；只看原生界面的布局。
set -euo pipefail
cd "$(dirname "$0")/.."
DEVICE="${1:-phone}"
OUT="${2:-out/preview-$DEVICE}"
source scripts/env.sh
export PATH="$NODE_HOME/bin:$PATH"
PAGES=entry/src/main/resources/base/profile/main_pages.json
BAK="$(mktemp)"
cp "$PAGES" "$BAK"
trap 'cp "$BAK" "$PAGES"; rm -f "$BAK"' EXIT
python3 - "$PAGES" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
if 'preview/Gallery' not in d['src']:
    d['src'].append('preview/Gallery')
json.dump(d, open(p, 'w'), indent=2)
PY
ABC=entry/.preview/default/intermediates/loader_out/default/ets/modules.abc
rm -f "$ABC"
# PreviewBuild 构建完会留下监视进程：等产物出来就结束它
node "$HVIGORW" --mode module -p module=entry@default -p product=default -p previewMode=true -p buildRoot=.preview PreviewBuild --no-daemon >/tmp/limon-preview-build.log 2>&1 &
BUILD=$!
for _ in $(seq 1 240); do
  [ -f "$ABC" ] && break
  kill -0 $BUILD 2>/dev/null || break
  sleep 1
done
sleep 2
pkill -P $BUILD 2>/dev/null || true
kill $BUILD 2>/dev/null || true
[ -f "$ABC" ] || { sed 's/\x1b\[[0-9;]*m//g' /tmp/limon-preview-build.log | grep -E "ERROR|Error" | head -20; exit 1; }
P="$PWD/entry/.preview/default/intermediates"
if [ "$DEVICE" = tablet ]; then
  RES=(2560 1600); DPI=320
else
  RES=(1080 2340); DPI=480
fi
BIN="$OHOS_NDK_HOME/previewer/common/bin"
PORT=40031
rm -rf "$OUT"
( cd "$BIN" && ./Previewer -refresh region -projectID 1 -ts trace_1 -j "$P/loader_out/default/ets" -s limonprev -cpm false \
  -device "$DEVICE" -shape rect -sd $DPI -or "${RES[0]}" "${RES[1]}" -cr "${RES[0]}" "${RES[1]}" -n entry -av ACE_2_0 \
  -url preview/Gallery -pages main_pages -arp "$P/res/default" -pm Stage -hsp "$P/res/default" -l zh_CN -cm light \
  -o portrait -lws $PORT -ljPath "$P/loader/default/loader.json" >/tmp/limon-previewer.log 2>&1 ) &
PREV=$!
python3 scripts/preview-grab.py $PORT "$OUT" 50 || true
pkill -f "limonprev" 2>/dev/null || true
wait $PREV 2>/dev/null || true
ls "$OUT"
