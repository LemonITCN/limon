#!/usr/bin/env bash
# 串行跑 Gradle：本机常有多个会话 / 任务同时构建安卓工程，同一时间只放一个 Gradle 构建（并行会挤爆内存）。
#   control/android/scripts/gradle-serial.sh <gradle 参数…>    例：scripts/gradle-serial.sh :app:testDebugUnitTest
# 锁是一个目录（mkdir 原子），和本机其他安卓工程共用；持锁进程没了或超过 2 小时的锁作废。固定带 --max-workers=4。
set -euo pipefail
cd "$(dirname "$0")/.."
LOCK="$HOME/.cache/lemon-galaxy/android-gradle.lock"
mkdir -p "$(dirname "$LOCK")"
waited=0
until mkdir "$LOCK" 2>/dev/null; do
  pid="$(cat "$LOCK/pid" 2>/dev/null || true)"
  age=$(( $(date +%s) - $(stat -f %m "$LOCK" 2>/dev/null || stat -c %Y "$LOCK" 2>/dev/null || date +%s) ))
  if { [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; } || [ "$age" -gt 7200 ]; then
    echo "清掉作废的 Gradle 锁（进程 ${pid:-?}，${age} 秒前）" >&2
    rm -rf "$LOCK"
    continue
  fi
  [ $((waited % 60)) -eq 0 ] && echo "等别的 Gradle 构建结束（进程 ${pid:-?}）……" >&2
  sleep 5
  waited=$((waited + 5))
done
echo $$ >"$LOCK/pid"
trap 'rm -rf "$LOCK"' EXIT
./gradlew --max-workers=4 "$@"
