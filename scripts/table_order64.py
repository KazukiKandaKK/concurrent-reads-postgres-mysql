#!/usr/bin/env python3
"""Tables of orderscan64.py main.  Rules written down before the measurement:
 - a run's value is the median of laps 3 to reps-2 of each session, averaged over the sessions;
 - only failed runs are left out;
 - a difference counts only if the ratio inside the same pass points the same way in every pass.
From the traces (every 2048 pages): how far apart are the sessions, in pages, at the same moment of laps 3 to reps-2?
usage: table_order64.py <directory with main1.json, main2.json and their traces> [names, default main1,main2]"""
import glob
import gzip
import json
import statistics as st
import sys

import numpy as np

D = sys.argv[1].rstrip("/")
names = (sys.argv[2] if len(sys.argv) > 2 else "main1,main2").split(",")
runs, meta = {}, []
for nm in names:
    try:
        d = json.load(open("%s/%s.json" % (D, nm)))
    except FileNotFoundError:
        print("no", nm)
        continue
    meta.append(d)
    for p, conds in d["passes"].items():
        for c, r in conds.items():
            assert (c, int(p)) not in runs, (c, p)
            runs[c, int(p)] = r
reps, NS = meta[0]["reps"], meta[0]["ns"]
P = sorted({p for _, p in runs})
C = list(dict.fromkeys(c for c, _ in runs))
bad = [k for k, r in runs.items() if not r["ok"]]
val = {c: {p: st.mean(st.median(v[2:reps - 2]) for v in runs[c, p]["ms"].values())
           for p in P if (c, p) in runs and runs[c, p]["ok"]} for c in C}
print("%s: %d passes, %d runs, failed %d %s; %s to %s" % (D, len(P), len(runs), len(bad), bad[:5], meta[0]["started"], meta[-1]["ended"]))
ans = {}
for (c, p), r in runs.items():
    ans.setdefault(c.split("-")[0], set()).update(r["answers"])
print("answers:", {k: sorted(v) for k, v in ans.items()})


def order_key(c):
    q, k = c.split("-", 1)
    kind = k.rstrip("0123456789")
    n = int(k[len(kind):] or 1)
    return (q, n, ["one", "one-rot", "one-runs", "own", "same", "rot", "runs", "shuf"].index(kind))


C.sort(key=order_key)

# apart: max - min and p75 - p25 of the progress of the sessions
apart = {}
for nm in names:
    for path in sorted(glob.glob("%s/%s.json.p*.trace.gz" % (D, nm))):
        rows = {}
        try:
            with gzip.open(path, "rt") as f:
                for line in f:
                    r = json.loads(line)
                    if not r["cond"].split("-")[1].startswith("one"):
                        rows.setdefault((r["cond"], r["pass"]), []).append(r["laps"])
        except EOFError:
            print("trace cut short:", path)
        for k, S in rows.items():
            prog = []
            lo, hi = 0, 1 << 60
            for laps in S:
                t, x = [], []
                for i, l in enumerate(laps):
                    every, nb = l[0], l[1]
                    tt = np.cumsum(np.array(l[2:], dtype=np.int64))
                    xx = np.minimum(np.arange(len(tt)) * every, nb) + i * nb
                    xx[-1] = (i + 1) * nb
                    t.append(tt)
                    x.append(xx)
                    if i == 2:
                        lo = max(lo, tt[0])
                    if i == reps - 3:
                        hi = min(hi, tt[-1])
                prog.append((np.concatenate(t), np.concatenate(x)))
            grid = np.arange(lo, hi, 2000)
            if len(grid) < 5:
                continue
            pos = np.array([np.interp(grid, a, b) for a, b in prog])
            apart[k] = (float(np.median(pos.max(0) - pos.min(0))),
                        float(np.median(np.percentile(pos, 75, 0) - np.percentile(pos, 25, 0))))

ev = meta[0]["pmu"].split(",") if meta[0]["pmu"] else []
pages = 133334
print("\n%-15s %8s %8s %8s %3s  %9s %8s  %s" % ("condition", "median", "min", "max", "n", "apart", "mid half", "  ".join("%s/page" % e for e in ev)))
for c in C:
    v = list(val[c].values())
    a = [apart[c, p] for p in P if (c, p) in apart]
    n = order_key(c)[1]
    pm = []
    for e in ev:
        x = [runs[c, p]["pmu"][e][0] / (n * reps * pages) for p in val[c] if e in runs[c, p].get("pmu", {})]
        pm.append("%*.1f" % (len(e) + 5, st.median(x)) if x else "-")
    print("%-15s %8.1f %8.1f %8.1f %3d  %9s %8s  %s" % (
        c, st.median(v), min(v), max(v), len(v), "%.0f" % st.median(x[0] for x in a) if a else "-",
        "%.0f" % st.median(x[1] for x in a) if a else "-", "  ".join(pm)))


def cmp(a, b):
    r = [val[a][p] / val[b][p] for p in P if p in val.get(a, {}) and p in val.get(b, {})]
    if not r:
        return None
    same = all(x > 1 for x in r) or all(x < 1 for x in r)
    return "%+6.1f%%  (%+.1f to %+.1f, %d passes)  %s" % (
        100 * (st.median(r) - 1), 100 * (min(r) - 1), 100 * (max(r) - 1), len(r), "same direction in all" if same else "MIXED")


print("\nratios inside the same pass")
for q in ("count", "sum"):
    for a, b in [("one-rot", "one"), ("one-runs", "one")]:
        print("  %-22s / %-10s %s" % (q + "-" + a, b, cmp(q + "-" + a, q + "-" + b)))
    for n in NS:
        for a, b in (("own%d", "one"), ("same%d", "own%d"), ("rot%d", "own%d"), ("runs%d", "own%d"), ("shuf%d", "own%d"),
                     ("rot%d", "same%d"), ("runs%d", "same%d"), ("shuf%d", "same%d"), ("runs%d", "rot%d"), ("runs%d", "one")):
            a, b = a % n, b % n if "%" in b else b
            x = cmp(q + "-" + a, q + "-" + b)
            if x:
                print("  %-22s / %-10s %s" % (q + "-" + a, b, x))
