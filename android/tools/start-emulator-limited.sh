#!/bin/bash
# 带资源限额启动 headless 模拟器：CPU 400%（=4 核）、内存 4G。
# 用法：sg kvm -c "/home/qpm/.dsh/bot/workspace/agents/sre/android/tools/start-emulator-limited.sh <avd> [port] [emulator 其他参数]"
# 说明：限额写在 systemd user scope 上，进程启动即在限额内，不会出现"迁移 cgroup 后既有内存页不迁移"的问题。
# 可选环境变量：EMU_MEM_MAX（默认 4G）、EMU_MEM_HIGH（默认不设，理由见 docs/EMULATOR-QA.md 3.1）。
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
. "$HERE/env.sh"

AVD="${1:?用法: start-emulator-limited.sh <avd-name> [port] [额外参数...]}"
shift || true
PORT="${1:-5554}"
if [[ "$PORT" != 5554 && "$PORT" != 5556 ]]; then
  echo "端口只能是 5554 或 5556（当前: $PORT）" >&2
  exit 2
fi
shift || true

EMU="$ANDROID_HOME/emulator/emulator"
if [[ ! -x "$EMU" ]]; then
  echo "找不到 emulator: $EMU" >&2
  exit 2
fi

# --- systemd user 总线 ---------------------------------------------------
# DSH 的 shell 不继承 XDG_RUNTIME_DIR；不兜底时 systemd-run --user 会报
#   "Failed to connect to bus: No medium found"
# 这是 shell 环境问题，与宿主内存/OOM 无关。别把它当成内存不足去停另一台设备。
if [[ -z "${XDG_RUNTIME_DIR:-}" || ! -d "${XDG_RUNTIME_DIR:-/nonexistent}" ]]; then
  XDG_RUNTIME_DIR="/run/user/$(id -u)"
fi
if [[ -S "$XDG_RUNTIME_DIR/bus" && -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]]; then
  DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
fi
export XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS

BUS_STATE="$(systemctl --user is-system-running 2>&1 || true)"
BUS_OK=0
case "$BUS_STATE" in
  running|degraded|starting) BUS_OK=1 ;;
esac
# 测试开关：强制走 system scope 兜底
if [[ "${EMU_FORCE_SYSTEM_SCOPE:-0}" == "1" ]]; then BUS_OK=0; fi

if [[ $BUS_OK -eq 1 ]]; then
  SCOPE_MODE=user
elif sudo -n true 2>/dev/null; then
  # 降级：user 总线连不上时改用 system scope（需要免密 sudo）。
  # 限额（CPUQuota/MemoryMax）照样生效，再用 --uid 降回当前用户，文件属主不变。
  SCOPE_MODE=system
  echo "[info] user 总线不可用（${BUS_STATE:-unknown}），改用 system scope + --uid=$(id -u)" >&2
else
  cat >&2 <<EOF
[错误] 连不上 systemd user 总线，且没有免密 sudo 可降级（状态: ${BUS_STATE:-unknown}）。
**这不是内存不足**：请不要按 OOM 归因，也不要因此停掉另一台模拟器。
  XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR}
  DBUS 地址=${DBUS_SESSION_BUS_ADDRESS:-<未设置>}
两种解法（任选其一）：
  1) 让当前环境带上总线变量后重跑：
     export XDG_RUNTIME_DIR=/run/user/\$(id -u)
     export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$(id -u)/bus
  2) 给当前用户配置免密 sudo（sudoers NOPASSWD），脚本会自动降级到 system scope，限额不变。
限额是硬要求，脚本不会退回"无限额启动"。
EOF
  exit 3
fi

# 同一 AVD 同时只允许一个 scope，避免 unit 名冲突报晦涩错误。
UNIT="emu-$AVD"
if [[ "$SCOPE_MODE" == user ]] && systemctl --user is-active --quiet "$UNIT.scope" 2>/dev/null; then
  echo "[错误] $UNIT.scope 已在运行；先确认设备归属并停掉旧实例，再启动。" >&2
  exit 4
fi

# --- 宿主水位：只记录，不作门槛 ------------------------------------------
# 门槛是"任一成立才减到单台"（available<2500MB / si-so 持续>1000KB/s / PSI full avg10>5），
# 不是禁止启动。这里打印真实数字，免得事后把总线错误误判成内存不足。
AVAIL_MB="$(awk '/^MemAvailable:/{printf "%d", $2/1024}' /proc/meminfo)"
SWAP_TOTAL_MB="$(awk '/^SwapTotal:/{printf "%d", $2/1024}' /proc/meminfo)"
SWAP_FREE_MB="$(awk '/^SwapFree:/{printf "%d", $2/1024}' /proc/meminfo)"
PSI_FULL="$(awk '/^full/{print $2}' /proc/pressure/memory 2>/dev/null || echo "n/a")"
echo "[info] 宿主: available=${AVAIL_MB}MB swap=$((SWAP_TOTAL_MB - SWAP_FREE_MB))/${SWAP_TOTAL_MB}MB PSI(${PSI_FULL:-n/a})"
if (( AVAIL_MB < 2500 )); then
  echo "[警告] available < 2500MB，按工作区规则应先确认是否只保留一台；脚本不代你拦，但请说明保留哪台。" >&2
fi

# 若当前 shell 打不开 /dev/kvm，自动套一层 sg kvm（kvm 组在 usermod 后需重登才生效）
KVM_OK=0
if [[ -r /dev/kvm && -w /dev/kvm ]]; then KVM_OK=1; fi

ARGS=("$EMU" -avd "$AVD" -no-window -no-audio -no-boot-anim -no-snapshot \
      -gpu swiftshader_indirect -port "$PORT")
if [[ $# -gt 0 ]]; then ARGS+=("$@"); fi
printf -v CMD '%q ' "${ARGS[@]}"

# MemoryHigh 默认不设：贴近 MemoryMax 会让 cgroup 提前回收、把 guest 页换到 swap，
# 表现为 QEMU 线程被 watchdog 判超时。需要时用 EMU_MEM_HIGH=... 显式开。
MEM_MAX="${EMU_MEM_MAX:-4G}"
LIMIT_PROPS=(-p "CPUQuota=400%" -p "MemoryMax=$MEM_MAX")
if [[ -n "${EMU_MEM_HIGH:-}" ]]; then
  LIMIT_PROPS+=(-p "MemoryHigh=$EMU_MEM_HIGH")
fi

if [[ $KVM_OK -eq 1 ]]; then
  PAYLOAD=(bash -c "exec $CMD")
else
  PAYLOAD=(sg kvm -c "exec $CMD")
fi

if [[ "$SCOPE_MODE" == user ]]; then
  CMDLINE=(systemd-run --user --scope --collect --unit="$UNIT" "${LIMIT_PROPS[@]}" "${PAYLOAD[@]}")
else
  CMDLINE=(sudo -n systemd-run --system --scope --collect --unit="$UNIT" "${LIMIT_PROPS[@]}"
           --uid="$(id -u)" --gid="$(id -g)" --setenv=HOME="$HOME" --setenv=PATH="$PATH"
           "${PAYLOAD[@]}")
fi

if [[ "${EMU_DRY_RUN:-0}" == "1" ]]; then
  echo "[dry-run] mode=$SCOPE_MODE kvm_ok=$KVM_OK limits=${LIMIT_PROPS[*]}"
  printf '[dry-run]'; printf ' %q' "${CMDLINE[@]}"; echo
  exit 0
fi

exec "${CMDLINE[@]}"