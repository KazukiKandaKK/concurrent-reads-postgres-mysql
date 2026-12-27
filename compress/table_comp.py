#!/usr/bin/env python3
"""The compression run as a table: medians over the passes, ratios inside each pass.  usage: table_comp.py results/ec2i
The value of one run: per session the median of its executions without the first two and the last two, averaged."""
import json
import os
import statistics as st
import sys

D = sys.argv[1]
NAME = {"e": "not compressed", "g": "pglz", "l": "lz4 (default)"}
for half, ns in (("short", (2, 8, 16, 32, 64)), ("long", (8, 64))):
    if not os.path.exists("%s/%s.json" % (D, half)):
        print("== %s: not run" % half)
        continue
    d = json.load(open("%s/%s.json" % (D, half)))
    n, T, A, bad = d["reps"], {}, {}, 0
    for p, rec in d["passes"].items():
        for c, r in rec.items():
            if not r["ok"]:
                bad += 1
                continue
            T.setdefault(c, {})[int(p)] = st.mean(st.median(v[2:n - 2]) for v in r["ms"].values())
            A.setdefault(c[1:5], set()).update(r["answers"])
    print("== %s: %s to %s, %d passes, %d executions per session, runs %d, failed %d, answers %s" % (
        half, d["started"], d["ended"], len(d["passes"]), n, sum(map(len, T.values())), bad, {k: sorted(v) for k, v in A.items()}))
    for c, v in sorted(T.items()):
        print("%-14s %8.1f ms  (%s)" % (c, st.median(v.values()), " ".join("%.1f" % v[p] for p in sorted(v))))

    def rel(a, c, note=""):
        x = [T[a][p] / T[c][p] for p in sorted(T[a]) if p in T[c]]
        print("  %-13s / %-13s %6.3f (%.3f to %.3f)%s %s" % (a, c, st.median(x), min(x), max(x), "" if min(x) > 1 or max(x) < 1 else "  MIXED", note))

    print("sharing one table, against a table each")
    for f in "egl":
        for q in ("head", "like"):
            for m in ns:
                o = "%s%s-own%d" % (f, q, m)
                for k in ("same", "far", "runs"):
                    a = "%s%s-%s%d" % (f, q, k, m)
                    if a in T and o in T:
                        rel(a, o, NAME[f])
    print("64 against 1 session, a table each")
    for f in "egl":
        for q in ("head", "like"):
            if f + q + "-one" in T:
                rel("%s%s-own64" % (f, q), f + q + "-one")
    print("compressed against not compressed")
    for f in "gl":
        for q in ("head", "like"):
            for k in ("one", "own64", "same64"):
                if "%s%s-%s" % (f, q, k) in T:
                    rel("%s%s-%s" % (f, q, k), "e%s-%s" % (q, k))
