#!/bin/bash
# 显式重启 proxy-break-watch：stop → 确认单实例退出 → start → 校验单实例 → 记录
# 用法：proxy-break-restart.sh "<为什么重启>"
# 产物：logs/proxy-break-restarts.log（一行一次，含 NRestarts 前后值）
#       logs/proxy-break-<date>.jsonl 里追加 {"t":"restart",...}，供斜率分析分段
set -uo pipefail
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/1000}
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REASON=${1:-manual}
LOG="$DIR/../logs/proxy-break-restarts.log"
UNIT=proxy-break-watch
mkdir -p "$DIR/../logs"

COUNT() { pgrep -f "^/bin/bash $DIR/proxy-break-watch\.sh$" | wc -l; }

BEFORE=$(systemctl --user show "$UNIT" -p NRestarts --value 2>/dev/null || echo "?")
systemctl --user stop "$UNIT" 2>/dev/null

for _ in $(seq 1 30); do
  [ "$(COUNT)" = "0" ] && break
  sleep 1
done
if [ "$(COUNT)" != "0" ]; then
  echo "ERROR: 旧进程未退出（剩余 $(COUNT) 个），未启动新实例" >&2
  echo "$(date -u +%FT%TZ) reason=$REASON before=$BEFORE STOP-FAILED procs=$(COUNT)" >> "$LOG"
  exit 1
fi

systemctl --user reset-failed "$UNIT" 2>/dev/null
if ! START_ERR=$(systemctl --user start "$UNIT" 2>&1); then
  echo "ERROR: start 失败: $START_ERR" >&2
  echo "$(date -u +%FT%TZ) reason=$REASON before=$BEFORE START-FAILED" >> "$LOG"
  exit 1
fi
sleep 3

sys_now=$(date -u +%FT%TZ)
procs=$(COUNT)
AFTER=$(systemctl --user show "$UNIT" -p NRestarts --value 2>/dev/null || echo "?")
PID=$(systemctl --user show "$UNIT" -p MainPID --value 2>/dev/null || echo "?")
STAMP=$(systemctl --user show "$UNIT" -p ExecMainStartTimestamp --value 2>/dev/null || echo "?")

OUT="$DIR/../logs/proxy-break-$(date -u +%Y%m%d).jsonl"
echo "{\"t\":\"restart\",\"ts\":\"$sys_now\",\"reason\":\"$REASON\",\"by\":\"sre\"}" >> "$OUT"
echo "$sys_now reason=$REASON before=$BEFORE after=$AFTER pid=$PID procs=$procs started=\"$STAMP\"" >> "$LOG"

if [ "$procs" != "1" ]; then
  echo "ERROR: 进程数 $procs（应为 1）" >&2
  exit 1
fi
echo "ok pid=$PID procs=$procs nrestarts=$BEFORE->$AFTER"
