#!/bin/bash
# 集群门禁与服务可用性检查（只读）
# 判据一：期望副本数 > 可用副本数（静默失效，如 0/1 AVAILABLE）。
# 判据二：runner 类 Deployment 实际是否能连通 GitHub（github.com/robots.txt 探测）。
#         防止仅通过进程存活判断、在网络断开时处于假绿状态。
#         用 github.com 而不是 api.github.com：后者未认证每 IP 每小时 60 次，
#         15s 一次的探针会自己打满配额再把自己判红。
# 同步要求：工作区副本 agents/sre/scripts/gate_check.sh 必须与本文件内容一致。
set -uo pipefail

bad=$(kubectl get deploy -A --no-headers \
  -o custom-columns='NS:.metadata.namespace,N:.metadata.name,AVAIL:.status.availableReplicas,DESIRED:.spec.replicas' 2>/dev/null \
  | awk '{a=$3+0; d=$4+0; if (a<d) printf "%s/%s available=%d desired=%d\n", $1, $2, a, d}')

runner_bad=""
for d in $(kubectl get deploy -n ci --no-headers -o custom-columns='N:.metadata.name' 2>/dev/null | grep -i runner); do
  # 若第一类判据已捕获，避免重复列出
  if [ -n "$bad" ] && echo "$bad" | grep -q "^ci/$d "; then
    continue
  fi
  pod=$(kubectl -n ci get pods -l "app=$d" --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
  if [ -n "$pod" ]; then
    if ! kubectl -n ci exec "$pod" -- /bin/bash -c 'curl -fsS --max-time 8 ${HTTP_PROXY:+-x "$HTTP_PROXY"} -o /dev/null https://github.com/robots.txt' >/dev/null 2>&1; then
      runner_bad="${runner_bad:+${runner_bad}
}ci/$d pod 在，但连不上 GitHub"
    fi
  fi
done

all_bad=""
if [ -n "$bad" ]; then
  all_bad="$bad"
fi
if [ -n "$runner_bad" ]; then
  all_bad="${all_bad:+${all_bad}
}$runner_bad"
fi

if [ -z "$all_bad" ]; then
  echo "GATE_CHECK=ok"
else
  echo "GATE_CHECK=bad"
  echo "$all_bad"
fi
