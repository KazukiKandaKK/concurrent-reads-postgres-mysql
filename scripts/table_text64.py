#!/usr/bin/env python3
"""Tables of textscan64.py.  Rules written down before the measurement, the same as table_order64.py:
 - a run's value is the median of laps 3 to reps-2 of each session, averaged over the sessions;
 - only failed runs are left out;
 - a difference counts only if the ratio inside the same pass points the same way in every pass.
usage: table_text64.py <directory> [names, default mainA,mainB]"""
import json
import statistics as st
import sys

D = sys.argv[1].rstrip("/")
names = (sys.argv[2] if len(sys.argv) > 2 else "mainA,mainB").split(",")
for nm in names:
    try:
        d = json.load(open("%s/%s.json" % (D, nm)))
    except FileNotFoundError:
        print("no", nm)
        continue
    reps = d["reps"]
    runs = {(c, int(p)): r for p, x in d["passes"].items() for c, r in x.items()}
    P = sorted({p for _, p in runs})
    C = list(dict.fromkeys(c for c, _ in runs))
    bad = [k for k, r in runs.items() if not r["ok"]]
    val = {c: {p: st.mean(st.median(v[2:reps - 2]) for v in runs[c, p]["ms"].values())
               for p in P if (c, p) in runs and runs[c, p]["ok"]} for c in C}
    ans = {}
    for (c, p), r in runs.items():
        ans.setdefault(c.split("-")[0], set()).update(r["answers"])
    print("\n== %s/%s: %d passes, %d runs, failed %d %s; %s to %s" % (D, nm, len(P), len(runs), len(bad), bad[:5], d["started"], d.get("ended")))
    print("answers:", {k: sorted(v) for k, v in ans.items()})

    def cmp(a, b):
        r = [val[a][p] / val[b][p] for p in P if p in val.get(a, {}) and p in val.get(b, {})]
        if not r:
            return None, ""
        same = all(x > 1 for x in r) or all(x < 1 for x in r)
        return st.median(r), "%+7.1f%% (%+.1f to %+.1f, %d)%s" % (
            100 * (st.median(r) - 1), 100 * (min(r) - 1), 100 * (max(r) - 1), len(r), "" if same else " MIXED")

    def pmu(c, e):
        x = []
        for p in val[c]:
            m = runs[c, p].get("pmu", {})
            if e in m and "instructions" in m:
                x.append(m[e][0] / m["instructions"][0])
        return st.median(x) if x else None

    qs = list(dict.fromkeys(c.split("-")[0] for c in sorted(C, key=lambda c: ["count", "len", "like", "plike", "xlike", "xhead"].index(c.split("-")[0]))))
    for q in qs:
        one = st.median(val[q + "-one"].values()) if val.get(q + "-one") else float("nan")
        print("\n%s: one scan %.1f ms; one scan, changed order %s" % (q, one, cmp(q + "-one-runs", q + "-one")[1]))
        for n in d["ns"]:
            o = "%s-own%d" % (q, n)
            if not val.get(o):
                continue
            print("  N=%-2d own    %8.1f ms (%.1f to %.1f)  against one scan %s  mem stall/instr %s" % (
                n, st.median(val[o].values()), min(val[o].values()), max(val[o].values()), cmp(o, q + "-one")[1], "%.4f" % pmu(o, "stall_backend_mem") if pmu(o, "stall_backend_mem") else "-"))
            for k in ("same", "runs", "far"):
                c = "%s-%s%d" % (q, k, n)
                if not val.get(c):
                    continue
                s = pmu(c, "stall_backend_mem")
                print("       %-6s %8.1f ms  against own %s%s  mem stall/instr %s" % (
                    k, st.median(val[c].values()), cmp(c, o)[1], "" if k == "same" else "  against same %s" % cmp(c, "%s-same%d" % (q, n))[1], "%.4f" % s if s else "-"))
