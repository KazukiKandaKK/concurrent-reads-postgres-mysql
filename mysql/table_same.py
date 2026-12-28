"""One table against separate tables, paired inside each pass.  usage: table_same.py <main.json>"""
import json, statistics as st, sys
d = json.load(open(sys.argv[1])); T = {}; P = d["passes"]
for p, rec in P.items():
    for c, x in rec.items(): T.setdefault(c, {})[p] = st.mean(st.median(m[2:-2]) for m in x["ms"].values())
print(d["server"], "passes", len(P), "runs", sum(len(r) for r in P.values()), "not ok", sum(not x["ok"] for r in P.values() for x in r.values()), "reads", sum(x["status"].get("Innodb_buffer_pool_reads", x["status"].get("reads")) for r in P.values() for x in r.values()))
f = lambda v: "%7.1f (%.1f-%.1f)" % (st.median(v), min(v), max(v))
for q in ("scan", "cover", "inrow", "inlz", "off", "look"):
    if q + "-one" not in T: continue
    print("%-6s one      %s" % (q, f(list(T[q + "-one"].values()))))
    for n in d["ns"]:
        o = T.get("%s-own%d" % (q, n))
        if not o: continue
        for k in ("same", "far"):
            s = T.get("%s-%s%d" % (q, k, n))
            if s: r = [s[p] / o[p] for p in s]; print("%-6s %2d  separate %s  %s %s  ratio %.2f (%.2f-%.2f)" % (q, n, f(list(o.values())), k, f(list(s.values())), st.median(r), min(r), max(r)))
