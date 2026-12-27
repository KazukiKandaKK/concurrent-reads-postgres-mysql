#!/usr/bin/env python3
"""1 to 64 serial scans side by side when the queries work on text.  The machinery (sessions, log parsing, traces,
passes in a drawn order) is orderscan64.py; this file only brings other queries and tables.

plan "short"  tables t01.. (scripts/order64_up.sh, the tables of results/ec2f): the text columns hold 6 letters
  count   select count(*)                                           (the reference: touches no column)
  len     select sum(length(stringu1))
  like    select count(*) ... where stringu1 like '%QQ%'
plan "long"   tables p01.. and x01.. (scripts/text64_up.sh): the same rows, each with 3,900 bytes of text
  plike   like '%...%' on p: the text is stored in the row
  xlike   like '%...%' on x: the text is stored in the TOAST table, two chunks found through its index
  xhead   like '...%'  on x: the whole value is fetched, only its first bytes are looked at

conditions (q = one of the queries)
  one, one-runs   one scan, usual order / the changed order
  own<N>          N different tables        same<N>   one table, usual order
  runs<N>         one table, every session its own order inside groups of about 1,024 pages of data, in runs of
                  about 32 (x: groups of 32 pages of the main table, one page = about 60 rows = 30 TOAST pages)
  far<N>          x only: one table, session k starts k/N of the table further on, so that the sessions never read
                  the same rows at the same time and share only the upper page of the TOAST index
usage: textscan64.py <plan> <outfile.json> <passes> [first pass] [reps]
environment: as orderscan64.py; ONLY=<condition,...> runs just these; XFAR group of far (a power of two, pages)
"""
import os

import orderscan64 as o

ONLY = [x for x in os.environ.get("ONLY", "").split(",") if x]
XFAR = int(os.environ.get("XFAR", "2048"))
o.Q = {
    "count": "select count(*) from %s",
    "len": "select sum(length(stringu1)) from %s",
    "like": "select count(*) from %s where stringu1 like '%%QQ%%'",
    "plike": "select count(*) from %s where body like '%%needle%%'",
    "xlike": "select count(*) from %s where body like '%%needle%%'",
    "xhead": "select count(*) from %s where body like 'ab%%'",
}


def plan(name, p):
    base = (p * 13) % o.T
    P = {}
    for q in {"short": ("count", "len", "like"), "long": ("plike", "xlike", "xhead")}[name]:
        f = {"p": "p", "x": "x"}.get(q[0], "t") if name == "long" else "t"
        tr = dict(trace=32 if f == "x" else 1024)

        def tab(k=0):
            return "%s%02d" % (f, (base + k) % o.T + 1)

        def runs(k):
            g, r = (32, 1) if f == "x" else (o.GROUP, o.RUN)
            return o.s(tab(), q, mode=2, key=1000 * p + k + 1, group=g, run=r, **tr)

        P[q + "-one"] = [o.s(tab(), q, **tr)]
        P[q + "-one-runs"] = [runs(0)]
        for n in o.NS:
            P["%s-own%d" % (q, n)] = [o.s(tab(k), q, **tr) for k in range(n)]
            P["%s-same%d" % (q, n)] = [o.s(tab(), q, **tr) for k in range(n)]
            P["%s-runs%d" % (q, n)] = [runs(k) for k in range(n)]
            if f == "x":
                P["%s-far%d" % (q, n)] = [o.s(tab(), q, mode=1, key=k * XFAR // n, group=XFAR, **tr) for k in range(n)]
    return {c: x for c, x in P.items() if not ONLY or c in ONLY}


o.plan = plan

if __name__ == "__main__":
    o.main()
