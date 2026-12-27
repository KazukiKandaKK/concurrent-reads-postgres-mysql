#!/usr/bin/env python3
"""The run with private pages and own orders as a table.  usage: table_both.py results/ec2k
Value of a run: per session the median without the first two and the last two executions, averaged over the sessions.
Ratios are taken inside each pass: median, lowest and highest pass."""
import json
import statistics as st
import sys

d = json.load(open(sys.argv[1] + "/both.json"))
n, T, A, bad = d["reps"], {}, {}, 0
for p, rec in d["passes"].items():
    for c, r in rec.items():
        if not r["ok"]:
            bad += 1
            continue
        T.setdefault(c, {})[int(p)] = st.mean(st.median(v[2:n - 2]) for v in r["ms"].values())
        A.setdefault(c[0], set()).update(r["answers"])
print("%s to %s, %d passes, runs %d, failed %d, answers %s" % (
    d["started"], d["ended"], len(d["passes"]), sum(map(len, T.values())), bad, {k: sorted(v) for k, v in A.items()}))
for c, v in sorted(T.items()):
    print("%-16s %8.1f ms  (%s)" % (c, st.median(v.values()), " ".join("%.1f" % v[p] for p in sorted(v))))


def ratio(a, b):
    x = [T[a][p] / T[b][p] for p in T[a] if p in T[b]]
    return "%.3f (%.3f to %.3f)%s" % (st.median(x), min(x), max(x), "" if min(x) > 1 or max(x) < 1 else " mixed")


for c in sorted(T, key=lambda c: (c[0], int("".join(k for k in c.split("-")[1] if k.isdigit())), c[-1], c)):
    f, w, m = c.split("-")
    k, N = w.rstrip("0123456789"), "".join(x for x in w if x.isdigit())
    if k != "own":
        print("%-16s / own %-32s / same %s" % (c, ratio(c, "%s-own%s-%s" % (f, N, m)), ratio(c, "%s-same%s-%s" % (f, N, m)) if k != "same" else "-"))
