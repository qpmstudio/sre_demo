#!/usr/bin/env python3
"""分析 probe-test CSV：每轮谁失败、有没有同轮 ≥2 台失败、失败时刻是否同秒。

用法: probe-fail-analysis.py /tmp/probe-test-20261209.csv
"""
import csv
import sys
from collections import Counter, defaultdict

CSV = sys.argv[1] if len(sys.argv) > 1 else "/tmp/probe-test.csv"

rows = []
with open(CSV, newline="") as f:
    for r in csv.DictReader(f):
        rows.append(r)

if not rows:
    sys.exit(f"no rows in {CSV}")

by_round = defaultdict(list)
per_pod = Counter()
fail_secs = Counter()
for r in rows:
    if r["ts"].startswith("#") or not r["ts"]:
        continue
    by_round[r["round"]].append(r)
    if r["rc"] != "0":
        per_pod[r["pod"]] += 1
        fail_secs[r["ts"]] += 1

rounds = len(by_round)
probes = sum(len(v) for v in by_round.values())
fails = sum(per_pod.values())
bad_rounds = {k: v for k, v in by_round.items() if sum(1 for x in v if x["rc"] != "0") >= 2}

print(f"file={CSV}")
print(f"rounds={rounds} probes={probes} fails={fails} rate={fails/probes:.3%} rounds_with_ge2_fail={len(bad_rounds)}")
print("per_pod:", dict(per_pod) or "none")
if bad_rounds:
    print("\n-- rounds with >=2 failures --")
    for k in sorted(bad_rounds):
        fl = sorted(x for x in bad_rounds[k] if x["rc"] != "0")
        print(k, "|", " ; ".join(f'{x["ts"]} {x["pod"]} rc={x["rc"]}' for x in bad_rounds[k] if x["rc"] != "0"))
        secs = Counter(x["ts"][:19] for x in fl)
        dup = {s: c for s, c in secs.items() if c >= 2}
        if dup:
            print("   same-second:", dup)
print("\n-- failure seconds (any pod) --")
for s, c in sorted(fail_secs.items())[-40:]:
    print(f"{s} x{c}")
