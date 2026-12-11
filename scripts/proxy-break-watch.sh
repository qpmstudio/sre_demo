#!/bin/bash
# 1 秒粒度探测经 192.168.3.155:7890 出网，记录每次断口的起止与 rc 类型。
# 输出 agents/sre/logs/proxy-break-<utc-date>.jsonl：
#   {"t":"start","ts":..,"rc":..,"err":..}   断口开始
#   {"t":"end","ts":..,"dur":..}              断口结束（dur 秒）
#   {"t":"hb","ts":..}                        每分钟心跳（用于算总运行时长）
set -uo pipefail
PROXY=${PROXY:-192.168.3.155:7890}
URL=${URL:-http://www.gstatic.com/generate_204}
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../logs"
mkdir -p "$DIR"
OUT=""
prev=ok
start_epoch=0
hb=0
first=1
while :; do
  ts=$(date -u +%FT%TZ)
  # 每次迭代重算输出文件，跨 UTC 零点自动轮转
  base="$DIR/proxy-break-$(date -u +%Y%m%d)"
  if [ "$OUT" != "$base.jsonl" ]; then
    OUT="$base.jsonl"
    if [ "$first" = 1 ]; then
      echo "{\"t\":\"boot\",\"ts\":\"$ts\",\"proxy\":\"$PROXY\"}" >> "$OUT"
      first=0
    fi
  fi
  err=$(curl -s -o /dev/null --max-time 3 -x "http://$PROXY" "$URL" 2>&1); rc=$?
  if [ $rc -ne 0 ]; then
    if [ "$prev" = ok ]; then
      start_epoch=$(date -u +%s)
      echo "{\"t\":\"start\",\"ts\":\"$ts\",\"rc\":$rc,\"err\":\"${err//\"/}\"}" >> "$OUT"
      prev=bad
    fi
  else
    if [ "$prev" = bad ]; then
      now=$(date -u +%s)
      echo "{\"t\":\"end\",\"ts\":\"$ts\",\"dur\":$((now - start_epoch))}" >> "$OUT"
      prev=ok
    fi
  fi
  hb=$((hb + 1))
  if [ $hb -ge 60 ]; then
    echo "{\"t\":\"hb\",\"ts\":\"$ts\"}" >> "$OUT"
    hb=0
  fi
  sleep 1
done
