"""Queries per second and counted searches by build, paired inside each round.  usage: table_sysbench.py <dir>"""
import glob, os, re, statistics as st, sys
R = {}
for f in sorted(glob.glob(sys.argv[1] + "/[0-9]*-oltp_*.txt")):
    r, v, w, n = os.path.basename(f)[:-4].split("-"); t = open(f).read()
    q, s = re.search(r"queries: +(\d+) +\(([\d.]+)", t).groups(); e = re.search(r"total number of events: +(\d+)", t).group(1)
    c, d = re.search(r"counted (-?\d+) disk (-?\d+)", t).groups(); err = re.search(r"ignored errors: +(\d+)", t).group(1)
    R.setdefault((w, int(n)), {}).setdefault((int(r) - 1) // 3, {})[v] = (float(s), int(c) / int(e), int(d), int(err))
for k, rounds in R.items():
    print(k, "rounds", len(rounds), "disk reads", sum(x[2] for y in rounds.values() for x in y.values()), "errors", sum(x[3] for y in rounds.values() for x in y.values()))
    for v in ("base", "nocount", "part"):
        q = [y[v][0] for y in rounds.values()]; c = [y[v][1] for y in rounds.values()]
        z = [100 * (y[v][0] / y["base"][0] - 1) for y in rounds.values()]
        print("  %-8s %8.0f q/s (%.0f to %.0f)  vs base %+.1f%% (%s)  counted per event %.3f (%.3f to %.3f)" % (v, st.median(q), min(q), max(q), st.median(z), " ".join("%+.1f" % x for x in z), st.median(c), min(c), max(c)))
