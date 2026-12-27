#!/usr/bin/env python3
"""The private-upper-pages run as a table.  usage: table_upper.py results/ec2j
The value of one run: per session the median of its executions without the first two and the last two, averaged.
Ratios and shares are taken inside each pass; the median and the range over the passes are printed.
loss of an arm = its time on one table - its time on a table each, both with the same private pages.
share of the loss gone = 1 - loss of this arm / loss as released."""
import json
import statistics as st
import sys

D = sys.argv[1]
d = json.load(open(D + "/upper.json"))
n, T, A, bad = d["reps"], {}, {}, 0
for p, rec in d["passes"].items():
    for c, r in rec.items():
        if not r["ok"]:
            bad += 1
            continue
        T.setdefault(c, {})[int(p)] = st.mean(st.median(v[2:n - 2]) for v in r["ms"].values())
        A.setdefault(c[0], set()).update(r["answers"])
N = max(d["ns"])
WHAT = {0: "as released", 1: "root private", 2: "level below private", 3: "both private", 7: "both private, shared pages visited"}
print("%s to %s, %d passes, %d executions per session, runs %d, failed %d, answers %s" % (
    d["started"], d["ended"], len(d["passes"]), n, sum(map(len, T.values())), bad, {k: sorted(v) for k, v in A.items()}))
for c, v in sorted(T.items()):
    print("%-14s %8.1f ms  (%s)" % (c, st.median(v.values()), " ".join("%.1f" % v[p] for p in sorted(v))))


def show(x):
    return "%7.3f (%.3f to %.3f)" % (st.median(x), min(x), max(x))


for f, name in (("e", "not compressed"), ("l", "lz4")):
    if f + "-one-p0" not in T:
        continue
    own = T["%s-own%d-p0" % (f, N)]
    print("== %s, %d sessions" % (name, N))
    one = [T[f + "-one-p%d" % m] for m in (0, 3)]
    print("  one session, both private / as released  " + show([one[1][p] / one[0][p] for p in one[1]]))
    for m in [m for m in (1, 2, 3, 7) if "%s-own%d-p%d" % (f, N, m) in T]:
        t = T["%s-own%d-p%d" % (f, N, m)]
        print("  a table each, %-34s / as released %s" % (WHAT[m], show([t[p] / own[p] for p in t])))
    for o in ("same", "far"):
        zero = T["%s-%s%d-p0" % (f, o, N)]
        for m in [m for m in (0, 1, 2, 3, 7) if "%s-%s%d-p%d" % (f, o, N, m) in T]:
            t, mine = T["%s-%s%d-p%d" % (f, o, N, m)], T["%s-own%d-p%d" % (f, N, m)]
            print("  %-5s %-34s against a table each, both this way %s   time / as released %s" % (
                o, WHAT[m], show([t[p] / mine[p] for p in t]), show([t[p] / zero[p] for p in t])))
            if m:
                print("        share of the loss gone %s" % show([1 - (t[p] - mine[p]) / (zero[p] - own[p]) for p in t]))
