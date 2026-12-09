# 基础设施故障与事件记录 (Incidents)

本文件记录基础设施相关的中断、故障与基线数据，供复盘与可靠性对比。

## 事故基线与历史

| 事件 ID | 起止时间 (UTC) | 持续时长 | 影响范围 | 丢失 Job | 人工介入 | 根因 | 检测手段 | 处置与恢复措施 |
|---|---|---|---|---|---|---|---|---|
| INC-20261206-01 | 2026-12-06T17:12:14Z ~ 2026-12-07T06:08:11Z | 12h 56m | CI runner 全线离线 (6 个 runner 停摆) | 0 | 1 次 (用户手动重启/更换网关节点) | 树莓派 (192.168.3.155) clash 境外代理节点全挂，国外流量 HTTP 502 / SSL 握手断开 | 人工发现 (晨间巡检与 PM 观察，集群侧零自动恢复能力) | 用户手动恢复树莓派 clash 节点；SRE 补全 runner 联网探针与 gate_check 连通性检测 |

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
