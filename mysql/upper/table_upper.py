"""One table against separate tables for every mode of the patch, paired inside each pass.  usage: table_upper.py <upper.json>"""
import json
import statistics as st
import sys

d = json.load(open(sys.argv[1]))
P, n, T = d["passes"], d["ns"][0], {}
for p, rec in P.items():
    for c, x in rec.items():
        T.setdefault(c, {})[p] = st.mean(st.median(v[2:-2] if d["reps"] > 5 else v[1:]) for v in x["ms"].values())
print(d["server"], "passes", len(P), "runs", sum(len(r) for r in P.values()), "not ok", sum(not x["ok"] for r in P.values() for x in r.values()),
      "reads", sum(x["status"]["Innodb_buffer_pool_reads"] for r in P.values() for x in r.values()))
NAME = {16: "released code", 0: "no counter", 8: "+ no index lock", 1: "+ root private", 2: "+ below root private", 3: "+ all upper pages private",
        11: "+ pages private, no lock", 7: "control: 3, shared visited", 15: "control: 11, shared visited"}


def f(v):
    return "%7.1f (%.1f-%.1f)" % (st.median(v), min(v), max(v))


for u in d["modes"]:
    o, s, w = T["own%d-u%d" % (n, u)], T["same%d-u%d" % (n, u)], T.get("far%d-u%d" % (n, u))
    r = [s[p] / o[p] for p in s]
    line = "%2d %-28s separate %s  same %s  ratio %.2f (%.2f-%.2f)" % (u, NAME.get(u, ""), f(list(o.values())), f(list(s.values())), st.median(r), min(r), max(r))
    if w:
        r = [w[p] / o[p] for p in w]
        line += "  far %.2f (%.2f-%.2f)  one %s" % (st.median(r), min(r), max(r), f(list(T["one-u%d" % u].values())))
    print(line)
