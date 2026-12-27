import json, statistics as st, glob, sys, os
D = sys.argv[1]; L = {}; T = {}
bad = 0
for f in sorted(glob.glob(D + "/t[0-9]-*.json")):
    b = os.path.basename(f)[3:-5]; d = json.load(open(f)); n = d["reps"]
    for p, rec in d["passes"].items():
        for c, r in rec.items():
            if not r["ok"]: bad += 1; continue
            T.setdefault((b, c), {})[int(p)] = st.mean(st.median(v[2:n - 2]) for v in r["ms"].values())
            L.setdefault((b, c), set()).update(r["answers"])
print("runs", sum(len(v) for v in T.values()), "failed", bad, "answers per query", {q: {a for (b, c), s in L.items() if c[1:5] == q for a in s} for q in ("head", "like")})
for (b, c), v in sorted(T.items()): print("%-7s %-14s %8.1f ms  (%s)" % (b, c, st.median(v.values()), " ".join("%.1f" % v[p] for p in sorted(v))))
print("\nratio, inside each pass: median (min to max)")
def rel(b, a, c):
    x = [T[b, a][p] / T[b, c][p] for p in sorted(T[b, a])]
    print("%-7s %-13s / %-12s %6.3f (%.3f to %.3f)%s" % (b, a, c, st.median(x), min(x), max(x), "" if len({i > 1 for i in x}) == 1 else "  MIXED"))
for b in ("base", "root", "direct"):
    for f in ("x", "d"):
        for q in ("head", "like"):
            for n in (2, 8, 64):
                o = "%s%s-own%d" % (f, q, n)
                for k in ("same", "far", "runs"):
                    a = "%s%s-%s%d" % (f, q, k, n)
                    if (b, a) in T: rel(b, a, o)
                if (b, f + q + "-one") in T and (b, o) in T: rel(b, o, f + q + "-one")
for a in ("head-one", "head-own64", "head-same64", "like-own64", "like-same64"): rel("direct", "d" + a, "x" + a)
