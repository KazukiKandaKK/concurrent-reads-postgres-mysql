#!/usr/bin/env python3
"""64 scans that fetch TOASTed text, with the upper pages of the TOAST index searched in private copies (upper-private.patch).
Is it the root page or the three pages below it?  Machinery: scripts/orderscan64.py.  Server: upper64_up.sh.

tables  e01.. STORAGE EXTERNAL, not compressed    l01.. compression lz4       query: body like 'ab%' (fetched, hardly looked at)
one / own<N> / same<N> / far<N> as in compress64.py: far = one table, session k starts k/N of it further on
-p<mode> toast_index_private: 0 as released, 1 root private, 2 the pages below the root private, 3 both,
         7 both private, and the shared pages are pinned and locked all the same (control: has to stay slow)
usage: upper64.py <plan> <outfile.json> <passes> [first pass] [reps]     ONLY=<condition,...>
"""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts"))
import orderscan64 as o

ONLY = [x for x in os.environ.get("ONLY", "").split(",") if x]
FAR = 2048
o.Q = {"head": "select count(*) from %s where body like 'ab%%'"}


def plan(name, p):
    base, n, P = (p * 13) % o.T, max(o.NS), {}
    for f in os.environ.get("FORMS", "e l").split():
        def tab(k=0):
            return "%s%02d" % (f, (base + k) % o.T + 1)

        def ses(k, m, **kw):
            return dict(o.s(trace=0, q="head", **kw), pre="set toast_index_private = %d;\n" % m)

        for m in (0, 3):
            P["%s-one-p%d" % (f, m)] = [ses(0, m, table=tab())]
        for m in ((0, 1, 2, 3, 7) if f == "e" else (0, 1, 2, 3)):  # the control with one form only
            P["%s-own%d-p%d" % (f, n, m)] = [ses(k, m, table=tab(k)) for k in range(n)]
            P["%s-same%d-p%d" % (f, n, m)] = [ses(k, m, table=tab()) for k in range(n)]
            P["%s-far%d-p%d" % (f, n, m)] = [ses(k, m, table=tab(), mode=1, key=k * FAR // n, group=FAR) for k in range(n)]
    return {c: x for c, x in P.items() if not ONLY or c in ONLY}


o.plan = plan
if __name__ == "__main__":
    o.main()
