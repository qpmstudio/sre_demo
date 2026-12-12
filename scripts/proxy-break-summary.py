#!/usr/bin/env python3
"""把 proxy-break-*.jsonl 汇总成断口表：起点 / 持续秒数 / 与上次间隔 / rc。

用法：
  scripts/proxy-break-summary.py            # 汇总 logs/ 下全部文件
  scripts/proxy-break-summary.py <file...>  # 只看指定文件
输出 markdown 表，可直接贴 issue。
"""
import glob
import json
import os
import sys
from datetime import datetime

LOG_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "logs")


def parse(ts):
    return datetime.strptime(ts, "%Y-%m-%dT%H:%M:%SZ")


def load(paths):
    rows = []
    for p in paths:
        with open(p) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    r = json.loads(line)
                except json.JSONDecodeError:
                    continue
                r["_src"] = os.path.basename(p)
                rows.append(r)
    rows.sort(key=lambda r: r.get("ts", ""))
    return rows


def file_ranges(rows):
    """每个输入文件的实际起止，防止「一个文件装两天」冒充 24h。"""
    by = {}
    for r in rows:
        by.setdefault(r.get("_src", "?"), []).append(r.get("ts", ""))
    print("| 文件 | 行数 | 起 | 止 | 跨度 |")
    print("|---|---|---|---|---|")
    for name in sorted(by):
        ts = sorted(t for t in by[name] if t)
        if not ts:
            continue
        span = int((parse(ts[-1]) - parse(ts[0])).total_seconds())
        print(f"| {name} | {len(by[name])} | {ts[0]} | {ts[-1]} | {span}s |")
    print()


def episodes(rows):
    out = []
    open_ep = None
    for r in rows:
        t = r.get("t")
        if t == "start":
            if open_ep:
                out.append(open_ep)
            open_ep = {"start": r["ts"], "rc": r.get("rc"), "end": None}
        elif t == "end" and open_ep:
            open_ep["end"] = r["ts"]
            open_ep["dur"] = r.get("dur")
            out.append(open_ep)
            open_ep = None
    if open_ep:
        open_ep["dur"] = None
        out.append(open_ep)
    return out


def main():
    files = sys.argv[1:] or sorted(glob.glob(os.path.join(LOG_DIR, "proxy-break-*.jsonl")))
    if not files:
        print("no proxy-break-*.jsonl found")
        return 1
    rows = load(files)
    ts_all = sorted(r["ts"] for r in rows if r.get("ts"))
    if ts_all:
        span_h = (parse(ts_all[-1]) - parse(ts_all[0])).total_seconds() / 3600
        start = ts_all[0][:16] + "Z"
        end = ts_all[-1][:16] + "Z"
        if span_h >= 23.0:
            print(f"# 断口表 · 24h（{start} ~ {end}，窗口 24h）")
        else:
            print(f"# 断口表 · 覆盖 {span_h:.1f}h（{start} ~ {end}，样本不足 24h）")
        print()
    file_ranges(rows)
    eps = episodes(rows)
    print(f"files={len(files)} rows={len(rows)} episodes={len(eps)}")
    print()
    print("| # | 断口起点 (UTC) | 持续 (s) | 距上次起点的间隔 | rc |")
    print("|---|---|---|---|---|")
    prev = None
    for i, ep in enumerate(eps, 1):
        gap = "-"
        if prev:
            gap = f"{int((parse(ep['start']) - parse(prev)).total_seconds())}s"
        dur = ep["dur"] if ep["dur"] is not None else "进行中"
        print(f"| {i} | {ep['start']} | {dur} | {gap} | {ep['rc']} |")
        prev = ep["start"]
    hb = [r["ts"] for r in rows if r.get("t") == "hb"]
    if hb:
        print(f"\n覆盖：{hb[0]} ~ {hb[-1]}（心跳 {len(hb)} 次）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
