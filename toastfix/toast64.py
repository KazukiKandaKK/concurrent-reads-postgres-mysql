#!/usr/bin/env python3
"""Up to 64 scans that fetch TOASTed values, on one of the three builds.  Machinery: scripts/orderscan64.py.

tables  x01.. the TOAST of PostgreSQL 19 (index lookup)   d01.. toast_flavour = 'direct' (build direct only)
query   head  body like 'ab%'       the value is fetched, hardly looked at
        like  body like '%needle%'  and searched
own<N> N tables   same<N> one table   far<N> one table, session k starts k/N of it further on
runs<N> one table, every session its own order inside groups of 32 pages of the main table
plans: direct (x and d side by side)   plain (x only, fewer conditions; builds base and root)
usage: toast64.py <plan> <outfile.json> <passes> [first pass] [reps]     ONLY=<condition,...>
"""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts"))
import orderscan64 as o

ONLY = [x for x in os.environ.get("ONLY", "").split(",") if x]
FAR = 2048
o.Q = {"head": "select count(*) from %s where body like 'ab%%'", "like": "select count(*) from %s where body like '%%needle%%'"}


def plan(name, p):
    base, big, P = (p * 13) % o.T, max(o.NS), {}
    for f in {"direct": "xd", "plain": "x"}[name]:
        def tab(k=0):
            return "%s%02d" % (f, (base + k) % o.T + 1)

        for q in ("head", "like"):
            n_ = f + q
            if q == "head":
                P[n_ + "-one"] = [o.s(tab(), q, trace=32)]
            for n in (o.NS if q == "head" else [big]):
                P["%s-own%d" % (n_, n)] = [o.s(tab(k), q, trace=32) for k in range(n)]
                P["%s-same%d" % (n_, n)] = [o.s(tab(), q, trace=32) for k in range(n)]
                if q == "head" and n == big:
                    P["%s-far%d" % (n_, n)] = [o.s(tab(), q, mode=1, key=k * FAR // n, group=FAR, trace=32) for k in range(n)]
                if q == "head" and f == "d":
                    P["%s-runs%d" % (n_, n)] = [o.s(tab(), q, mode=2, key=1000 * p + k + 1, group=32, run=1, trace=32) for k in range(n)]
    return {c: x for c, x in P.items() if not ONLY or c in ONLY}


o.plan = plan
if __name__ == "__main__":
    o.main()
