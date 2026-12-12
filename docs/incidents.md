# 基础设施故障与事件记录 (Incidents)

本文件记录基础设施相关的中断、故障与基线数据，供复盘与可靠性对比。

## 事故基线与历史

| 事件 ID | 起止时间 (UTC) | 持续时长 | 影响范围 | 丢失 Job | 人工介入 | 根因 | 检测手段 | 处置与恢复措施 |
|---|---|---|---|---|---|---|---|---|
| INC-20261206-01 | 2026-12-06T17:12:14Z ~ 2026-12-07T06:08:11Z | 12h 56m | CI runner 全线离线 (6 个 runner 停摆) | 0 | 1 次 (用户手动重启/更换网关节点) | 树莓派 (192.168.3.155) clash 境外代理节点全挂，国外流量 HTTP 502 / SSL 握手断开 | 人工发现 (晨间巡检与 PM 观察，集群侧零自动恢复能力) | 用户手动恢复树莓派 clash 节点；SRE 补全 runner 联网探针与 gate_check 连通性检测 |
| INC-20261210-01 | 2026-12-09T13:37Z 起每小时一次，持续中 | 单次约 30s | 六个 runner 的 GitHub 连通性探针短时失败；Pod 未被摘（30s < 45s） | 0 | 0 | 192.168.3.155（树莓派，OpenWrt + clash/mihomo）上代理进程每小时重启一次，7890 短暂不监听 | SRE 六台并行探测 + probe-events 快照 + PM 1 秒粒度探针 | 待查：需要 .155 的 LuCI/SSH 权限；探针配置未改 |

## 证据与复核记录

- **中断开始证据**：
  - `ci/paidia-runner-pr`: `2026-12-06T17:12:14Z` 起报 `Runner connect error: The SSL connection could not be established`
  - `ci/github-runner`: `2026-12-06T17:07:34Z` 起报 `Runner connect error`
  - `ci/angind-runner`: `2026-12-06T17:22:58Z` 起报 `Runner connect error`
  - 网关代理表现：`curl -x http://192.168.3.155:7890 http://www.baidu.com/` 返回 200（国内直连正常）；`http://example.com` 返回 502；`https://api.github.com/zen` 返回 000。
- **恢复证据**：
  - `2026-12-07T06:08:11Z` 境外节点恢复通畅，runner 重试成功重新注册：`Listening for Jobs`
  - 14:00 复核：`gh api /rate_limit` 剩余 4998，6 个 runner Deployment 全部 1/1。
- **队列与作业损失**：
  - 中断窗口内 GitHub 侧 0 次 run，未造成作业丢失或队列挤压。
- **暴露的缺陷与改进**：
  - 假绿问题：`github-runner`、`tododemo-runner`、`paidia-runner` 缺乏连通性探针，断网时仍维持 1/1 Running。
  - 假红问题：`angind-runner`、`angind-runner-android`、`paidia-runner-pr` 的探针以「最新 diag 日志含 `Listening for Jobs`」为判据，上游 2026-12-07T18:08Z 改日志格式后该字符串消失，`paidia-runner-pr` 连续 4889 次 Unhealthy、Deployment 0/1，而 runner 在 GitHub 侧 `online`。
  - 改进：六个 runner 统一为一条 readinessProbe —— `pgrep Runner.Listener` + 经 HTTP_PROXY 探 `https://github.com/robots.txt`；删掉日志字符串判据；`gate_check.sh` 增加第二类连通性检查。

## INC-20261206-01 后续跟踪

- INC-20261206-01 后续：eof 1.41/h/runner，三连期望 3395h（独立性待验证）。

## INC-20261210-01 每小时代理重启（192.168.3.155）

**现象**：runner 的 GitHub 探针每小时在同一时段短暂失败，形态是「先 rc=7（7890 不监听），约 10–20 秒后转 rc=28（进程回来、上游未通），再过十几秒恢复 200」。

**相位漂移**（实测首次失败时刻，UTC）：

| 日期 | 时刻 |
|---|---|
| 12-09 | 13:37:19、16:40:19、17:40:16、18:40:42、19:41:10/11、21:41:55/56、22:42:26/49 |
| 12-10 | 00:43:11–00:44:36（多次 DOWN/UP）、01:44:11–01:44:37 |

每小时后移 27–60 秒。**cron `0 * * * *` 不会漂**，所以更像 `while true; do …; sleep 3600; done` 的循环体，或 `OnUnitActiveSec=1h`（按上次激活 +1h 排）的 systemd timer，或代理自身的订阅刷新周期。

**证据**：
- PM 1 秒粒度：`01:44:11–01:44:20Z` 连续 8 次 `curl (7) couldn't connect 192.168.3.155:7890`；`01:44:21–01:44:37Z` 转 `(28) timed out`；`01:44:40Z` 恢复 200。
- SRE 2 秒 TCP 探针（`/tmp/proxy-mon.sh`，00:04:20Z–01:10:00Z）：`00:43:11–00:44:36Z` 同一窗口内多次 DOWN/UP，与 PM 观测一致。
- 六台并行测试（15:00–18:11Z，720 轮 / 4320 次）：失败 46 次（1.065%），4 轮 ≥2 台同秒失败，其中两轮六台全挂（16:40:13Z rc=28、17:40:16Z rc=7）；**没有任何连续两轮失败**，断口短于 15 秒周期。
- 背景抖：43 分钟内 5 次孤立 `SSL_ERROR_SYSCALL`（约 0.2%），不扎堆，与每小时重启无关。

**判定**：Pod 一直没被摘是因为 `failureThreshold 3 × 15s = 45s > 30s`，属预期行为；探针不加 retry，否则会把每小时的真故障抹成噪音。

**权限现状（2026-12-10）**：
- SSH 22：`root`/`qpm` 均 `Permission denied (publickey)`，本机无可用私钥。
- Web：80/443 302 → `/cgi-bin/luci/`（OpenWrt LuCI），需口令。
- 9090 clash external-controller：`/version`、`/configs`、`/connections` 均 `{"message":"Unauthorized"}`。

**待办**：拿到 .155 权限后在断口前后取证 —— `systemctl list-timers --all`（找下一次触发对齐 01:44 的 timer）、`journalctl --since "01:40" --until "01:50"`、`systemctl status <proxy-unit>` 看 `Main PID`/`NRestarts`、`ps -eo lstart,cmd | grep -i clash`；若在 docker 里则 `docker inspect --format '{{.RestartCount}}'` + `docker events --since`。

## INC-20261210-01 后续：24h 观测与备选止血（2026-12-10）

- **1 秒观测已起**：`scripts/proxy-break-watch.sh`（systemd user transient unit `proxy-break-watch`，`Restart=always`），经 7890 探 `gstatic.com/generate_204`，`--max-time 3`；只记翻转（start 带 rc+curl 错误、end 带持续秒数）+ 每分钟心跳，写入 `agents/sre/logs/proxy-break-<date>.jsonl`。汇总用 `scripts/proxy-break-summary.py`，出「起点/持续/间隔/rc」表。宿主重启后 transient unit 不会自恢复，需手工重起（命令见 issue #6）。
- **斜率**：有效相邻间隔 3597/3626/3628/3631/3660s，均值 ≈3628s（每小时 +28s）；缺口 20:xx、23:xx 补齐后才能定到 ±5s。
- **rc 形态**：每次以 7（7890 拒连）开头、28（上游未通）收尾，指向进程重启，不是代理内部重连。
- **取证清单**（拿到 .155 权限后 5 分钟）：`ps -eo lstart,cmd | grep -iE "clash|mihomo|openclash|sing-box"` 看 START 是否≈断口 → 是则进程重启；`systemctl list-timers --all` 找 `OnUnitActiveSec=1h` → OpenWrt cron 在 `/etc/crontabs/root` → `logread | grep -iE "clash|mihomo|restart"` → docker `RestartCount/StartedAt`。完整版在 `qpmstudio/sre_demo#6`。
- **备选止血（未落地）**：六台 `readinessProbe.failureThreshold 3→6`（45s→90s）。断口 30s + 恢复尾巴 26s ≈ 56s，45s 只剩 15s 余量。风险是 90s 内真故障不摘 Pod。触发条件：连续两次断口 >45s，或恢复尾巴拉长。若加 retry，参数必须是 `--max-time 4 --retry 1 --retry-delay 1 --retry-all-errors` + `timeoutSeconds: 12`。
- **不动**：六台探针、Deployment 清单、workflow 均不改。

## INC-20261210-01 更正：轮转 bug 与 rc7 口径（2026-12-11）

- `proxy-break-watch.sh` 原先只在启动时计算输出文件名，跨 UTC 零点后继续写前一天文件，导致 `proxy-break-20261210.jsonl` 混入 900 行 12-11 数据。已改为循环内逐次重算，并以 fake-date 注入验证 23:59:58→00:00:01 正确换文件；混入数据按 `ts` 拆回（12-10 保留 1465 行，其余归 12-11；总行数不变）。重启前旧脚本仍写入了 2 行心跳到 12-10 文件，已一并移回。
- summary 增加每文件实际起止表，避免「一个文件装两天」。
- 口径更正：含 rc7 的簇 16 个；另有 6 轮只有 rc28、无 rc7。「每小时一次重启」是基于 16 轮 rc7 推断，rc28-only 轮次需 .155 侧 `ps -eo lstart` 才能区分重启与上游抖动。

## INC-20261210-01 零点重启说明（2026-12-12）

- **00:00:37Z 的 stop/start 是 SRE 手动执行，不是脚本**：为加载 `boot` 标记补丁，旧 bash 进程已把脚本读进内存，改文件不重启不生效。`NRestarts=0`、`ExecMainStartTimestamp=00:00:37Z`、单实例、父进程 `systemd[1283]`。
- **相位基准在 00:00:37Z 重置一次**；随后 00:04–00:05 为验证重启脚本又重启 3 次（其中一次 start 失败，unit 停机 15s 后恢复），`jsonl` 中共 4 条 `{"t":"restart"}` 标记。
- **覆盖缺口**：00:03:58–00:04:13（15s）、00:04:47–00:05:05（18s）、00:05:34–00:05:49（15s）；其余心跳连续（最长 100s，含重启本身）。
- **watcher 自 00:05Z 起改为持久 user unit**：`~/.config/systemd/user/proxy-break-watch.service`（`Restart=always`、`RestartSec=5`、固定 `WorkingDirectory`），已 `enable --now`，宿主重启可自起（需 linger）。仓库副本在 `systemd/proxy-break-watch.service`。
- **重启流程固化**：`scripts/proxy-break-restart.sh "<原因>"` —— stop → 等进程归零 → `reset-failed` → start → 校验单实例 → 写 `{"t":"restart"}` 与 `logs/proxy-break-restarts.log`。以后不要直接 `systemctl restart`，否则相位重置不留痕。


### 待办

- [x] 00:00:37Z 的 stop/start 起因：**已确认是 SRE 手动**（为加载 `boot` 标记补丁，理由见本节首条），不是脚本、不是 cron，因此不进 `NRestarts` 计数。无需再查。
- [ ] 若以后再现「`NRestarts=0` 且时间不在 `restart` 标记里」的重启，按 `logs/proxy-break-restarts.log` + 父进程/`journalctl -u proxy-break-watch` 排查；判定标准：正常重启必有一行 `reason=... by=sre`。
