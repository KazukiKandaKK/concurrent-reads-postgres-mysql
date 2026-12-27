#!/usr/bin/env python3
"""Up to 64 scans that fetch TOASTed English text, stored uncompressed or compressed.  Machinery: scripts/orderscan64.py.

tables (compress/compress64_up.sh; the same rows in all forms of one half)
  e01..  STORAGE EXTERNAL, not compressed    g01..  compression pglz    l01..  compression lz4 (the default of 19)
query   head  body like 'ab%'       fetched (and decompressed), hardly looked at
        like  body like '%needle%'  and searched
one   a single scan            own<N>   N tables         same<N>  one table
far<N>  one table, session k starts k/N of it further on
runs<N> one table, every session its own order inside groups of 32 pages of the main table
plans: short (3,900 bytes: e, g, l)   long (16,000 bytes: e, l)
usage: compress64.py <plan> <outfile.json> <passes> [first pass] [reps]     ONLY=<condition,...>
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
    small = name == "short"
    tr = 32 if small else 0  # the long half's main table is too small for the position trace
    for f in ("egl" if small else "el"):
        def tab(k=0):
            return "%s%02d" % (f, (base + k) % o.T + 1)

        for q in ("head", "like"):
            c = f + q
            P[c + "-one"] = [o.s(tab(), q, trace=tr)]
            # the middle counts only for the default form; the long texts only at 8 and the largest count
            ns = [big] if q == "like" else (o.NS if small and f == "l" else [n for n in o.NS if n in (2, 8, big)] if small else [n for n in o.NS if n in (8, big)])
            for n in ns:
                P["%s-own%d" % (c, n)] = [o.s(tab(k), q, trace=tr) for k in range(n)]
                P["%s-same%d" % (c, n)] = [o.s(tab(), q, trace=tr) for k in range(n)]
            if q == "head" and f == "l" and small:
                P["%s-far%d" % (c, big)] = [o.s(tab(), q, mode=1, key=k * FAR // big, group=FAR, trace=tr) for k in range(big)]
                P["%s-runs%d" % (c, big)] = [o.s(tab(), q, mode=2, key=1000 * p + k + 1, group=32, run=1, trace=tr) for k in range(big)]
    return {c: x for c, x in P.items() if not ONLY or c in ONLY}


o.plan = plan
if __name__ == "__main__":
    o.main()
