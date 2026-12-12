#!/usr/bin/env python3
"""把 k8s 里 readiness probe 失败事件按「增量」落盘留档。

k8s 事件是从最后一次更新算保留 1 小时，且只有聚合 count，单次失败的时刻会丢。
每 5 分钟抓一次 `kubectl get events -A -o json`，对每条 readiness probe failed
事件算 delta = 本次 count - 上次该 pod+message 的 count（首次写全量），追加到
agents/sre/logs/probe-events.jsonl，保留 7 天。

这样一行 = 一次观测的增量：delta 回答「这 5 分钟里失败了几次」，
ts 是 lastTimestamp 的秒值，可跨 pod 对齐判断是否同秒。

用法:
  ci-events-snapshot.py --dry-run     # 只打印将要写入的行，不落盘
  ci-events-snapshot.py               # 实际写入
"""
import json
import os
import subprocess
import sys
import time

BASE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOG = os.path.join(BASE, "logs", "probe-events.jsonl")
KEEP_DAYS = 7
MATCH = "readiness probe failed"


def event_time(ev):
    return ev.get("lastTimestamp") or ev.get("eventTime") or ev.get("firstTimestamp") or ""


def load_lines():
    lines = []
    if not os.path.exists(LOG):
        return lines
    with open(LOG, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                r = json.loads(line)
            except json.JSONDecodeError:
                continue
            r["message"] = r.get("message", "").strip()
            lines.append(r)
    return lines


def collect():
    raw = subprocess.run(
        ["kubectl", "get", "events", "-A", "-o", "json"],
        capture_output=True, text=True, timeout=60,
    )
    if raw.returncode != 0:
        sys.exit(f"kubectl get events failed: {raw.stderr.strip()}")
    out = []
    for ev in json.loads(raw.stdout).get("items", []):
        msg = ev.get("message", "")
        if MATCH not in msg.lower():
            continue
        inv = ev.get("involvedObject", {})
        out.append({
            "ts": event_time(ev),
            "pod": inv.get("name", ""),
            "namespace": inv.get("namespace", ""),
            "message": msg.strip(),
            "count": int(ev.get("count", 0) or 0),
            "first_ts": ev.get("firstTimestamp", ""),
        })
    return out


def main():
    dry = "--dry-run" in sys.argv
    old = load_lines()
    last = {}
    for r in old:
        last[(r.get("namespace"), r.get("pod"), r.get("message"), r.get("first_ts"))] = r

    events = collect()
    new_rows = []
    for ev in events:
        k = (ev["namespace"], ev["pod"], ev["message"], ev["first_ts"])
        prev = last.get(k)
        prev_count = prev["count"] if prev else 0
        delta = ev["count"] - prev_count
        if prev is not None and delta <= 0:
            continue  # 没有新增失败，不重复落行
        row = dict(ev)
        row["delta"] = ev["count"] if prev is None else delta
        row["prev_ts"] = prev["ts"] if prev else ""
        new_rows.append(row)
        last[k] = row

    cutoff = time.time() - KEEP_DAYS * 86400
    kept = []
    for r in old:
        try:
            t = time.mktime(time.strptime(r.get("ts", "")[:19], "%Y-%m-%dT%H:%M:%S"))
        except (ValueError, TypeError):
            t = time.time()
        if t >= cutoff:
            kept.append(r)
    kept.extend(new_rows)
    pruned = len(old) - (len(kept) - len(new_rows))

    print(f"events_matched={len(events)} appended={len(new_rows)} kept={len(kept)} pruned={pruned} log={LOG}")
    for r in new_rows:
        print(" +", json.dumps({k: r[k] for k in ("ts", "pod", "count", "delta", "prev_ts", "message")}, ensure_ascii=False))

    if dry:
        print("dry-run: nothing written")
        return

    os.makedirs(os.path.dirname(LOG), exist_ok=True)
    tmp = LOG + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        for r in kept:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
    os.replace(tmp, LOG)


if __name__ == "__main__":
    main()
