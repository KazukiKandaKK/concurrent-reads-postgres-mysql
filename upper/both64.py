#!/usr/bin/env python3
"""Does an own block order per scan help once the upper pages of the TOAST index are out of the way?
Tables, query and toast_index_private as in upper64.py.  -p0 as released, -p3 root and level below in private copies.

own<N>   a table each, usual order              same<N>  one table, usual order
runs<N>  one table, every session its own order of the pages inside groups of 32 pages (as in the earlier runs;
         32 pages of the table lead to about 11 leaf pages of the TOAST index)
wide<N>  the same with groups of 256 pages (about 90 leaf pages)
far<N>   one table, session k starts k/N of it further on       ownruns<N>  a table each, own orders, groups of 32
usage: both64.py <plan> <outfile.json> <passes> [first pass] [reps]     ONLY=<condition,...>
"""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts"))
import orderscan64 as o

ONLY = [x for x in os.environ.get("ONLY", "").split(",") if x]
FAR = 2048
o.Q = {"head": "select count(*) from %s where body like 'ab%%'"}


def plan(name, p):
    base, big, P = (p * 13) % o.T, max(o.NS), {}
    for f in os.environ.get("FORMS", "e l").split():
        def tab(k=0):
            return "%s%02d" % (f, (base + k) % o.T + 1)

        def ses(k, m, **kw):
            return dict(o.s(trace=0, q="head", **kw), pre="set toast_index_private = %d;\n" % m)

        def shuf(k, m, group, t):
            return ses(k, m, table=t, mode=2, key=1000 * p + k + 1, group=group, run=1)

        for n in (o.NS if f == "e" else [big]):
            for m in (0, 3):
                P["%s-own%d-p%d" % (f, n, m)] = [ses(k, m, table=tab(k)) for k in range(n)]
                P["%s-same%d-p%d" % (f, n, m)] = [ses(k, m, table=tab()) for k in range(n)]
                P["%s-runs%d-p%d" % (f, n, m)] = [shuf(k, m, 32, tab()) for k in range(n)]
                if n == big:
                    P["%s-wide%d-p%d" % (f, n, m)] = [shuf(k, m, 256, tab()) for k in range(n)]
        if f == "e":
            P["e-far%d-p3" % big] = [ses(k, 3, table=tab(), mode=1, key=k * FAR // big, group=FAR) for k in range(big)]
            P["e-ownruns%d-p3" % big] = [shuf(k, 3, 32, tab(k)) for k in range(big)]
    return {c: x for c, x in P.items() if not ONLY or c in ONLY}


o.plan = plan
if __name__ == "__main__":
    o.main()
