#!/usr/bin/env python3
"""把 k8s 里 readiness probe 失败事件落盘留档。

k8s 事件只保留 1 小时，事后无法回答「是不是同一秒一起挂」。每 5 分钟抓一次
`kubectl get events -o json`，把 Unhealthy/Readiness probe failed 的条目追加到
agents/sre/logs/probe-events.jsonl，按 (namespace, pod, first_ts) 去重、count 取大值，
保留 7 天。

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


def load():
    rows = {}
    if not os.path.exists(LOG):
        return rows
    with open(LOG, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                r = json.loads(line)
            except json.JSONDecodeError:
                continue
            rows[r.get("key", "")] = r
    return rows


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
        key = f"{inv.get('namespace','')}/{inv.get('name','')}/{ev.get('firstTimestamp','')}"
        out.append({
            "key": key,
            "ts": event_time(ev),
            "pod": inv.get("name", ""),
            "namespace": inv.get("namespace", ""),
            "message": msg,
            "count": int(ev.get("count", 0) or 0),
            "first_ts": ev.get("firstTimestamp", ""),
        })
    return out


def main():
    dry = "--dry-run" in sys.argv
    rows = load()
    seen = collect()
    added, updated = [], []

    for r in seen:
        old = rows.get(r["key"])
        if old is None:
            rows[r["key"]] = r
            added.append(r)
        elif r["count"] > old["count"] or r["ts"] > old.get("ts", ""):
            old["count"] = max(old["count"], r["count"])
            old["ts"] = max(old.get("ts", ""), r["ts"])
            updated.append(old)

    cutoff = time.time() - KEEP_DAYS * 86400
    kept = {}
    for k, r in rows.items():
        try:
            t = time.mktime(time.strptime(r["first_ts"][:19], "%Y-%m-%dT%H:%M:%S"))
        except (ValueError, TypeError):
            t = time.time()
        if t >= cutoff:
            kept[k] = r
    pruned = len(rows) - len(kept)

    print(f"events_matched={len(seen)} new={len(added)} updated={len(updated)} pruned={pruned} total={len(kept)} log={LOG}")
    for r in added:
        print(" +", json.dumps({k: r[k] for k in ("ts", "namespace", "pod", "count", "message")}, ensure_ascii=False))

    if dry:
        print("dry-run: nothing written")
        return

    os.makedirs(os.path.dirname(LOG), exist_ok=True)
    tmp = LOG + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        for r in sorted(kept.values(), key=lambda x: x["first_ts"]):
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
    os.replace(tmp, LOG)


if __name__ == "__main__":
    main()
