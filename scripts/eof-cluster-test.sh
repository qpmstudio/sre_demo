#!/bin/bash
# 六台 runner 并行探测 GitHub 连通性，每轮每台落一行 CSV，用于判断失败是散点还是同轮扎堆。
# 用法: eof-cluster-test.sh [count] [interval_s]     默认 720 轮 × 15s ≈ 3h
# 输出: /tmp/probe-test-<utc-date>.csv
#   ts,pod,rc,round   每台每轮一行；rc=0 成功，其余为失败（err 单独一行以 # 开头）
set -uo pipefail

DEPLOYS="github-runner tododemo-runner paidia-runner paidia-runner-pr angind-runner angind-runner-android"
# 兼容旧用法 eof-cluster-test.sh <deploy> [count] [interval]
case " $DEPLOYS " in
  *" ${1:-} "*) DEPLOYS="$1"; shift ;;
esac
COUNT=${1:-720}
INTERVAL=${2:-15}
OUT=${PROBE_CSV:-/tmp/probe-test-$(date -u +%Y%m%d).csv}
PROBE='pgrep -f "[R]unner.Listener" >/dev/null && curl -fsS --max-time 8 ${HTTP_PROXY:+-x "$HTTP_PROXY"} -o /dev/null https://github.com/robots.txt'

if [ ! -s "$OUT" ]; then
  echo "ts,pod,rc,round" > "$OUT"
  echo "start=$(date -u +%FT%TZ) deploys=\"$DEPLOYS\" count=$COUNT interval=${INTERVAL}s" >&2
fi

for i in $(seq 1 "$COUNT"); do
  round=$(date -u +%Y%m%dT%H%M%SZ)
  pids=()
  for d in $DEPLOYS; do
    pod=$(kubectl -n ci get pods -l "app=$d" --field-selector=status.phase=Running \
      -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
    if [ -z "$pod" ]; then
      echo "$round,nopod:$d,255,$round" >> "$OUT"
      continue
    fi
    (
      ts=$(date -u +%FT%TZ)
      out=$(kubectl -n ci exec "$pod" -c runner -- /bin/bash -c "$PROBE" 2>&1)
      rc=$?
      echo "$ts,$pod,$rc,$round" >> "$OUT"
      if [ $rc -ne 0 ]; then
        err=$(echo "$out" | grep -v '^command terminated' | tail -1 | tr -d '\r')
        echo "# $ts $pod rc=$rc $err" >> "$OUT.err"
      fi
    ) &
    pids+=($!)
  done
  wait "${pids[@]}"
  sleep "$INTERVAL"
done
echo "end=$(date -u +%FT%TZ)" >&2
echo "csv=$OUT err=$OUT.err"
