#!/usr/bin/env python3
"""Rows for mysql_up.sh: id, k (a permutation of 0..N-1), the 16 Wisconsin columns, and for the long tables a body.
usage: gen_rows.py <wisc or wisc+body file> <out> <rows>"""
import math
import sys

n = int(sys.argv[3])
m = int(n * 0.6180339887) | 1
while math.gcd(m, n) != 1:
    m += 2
with open(sys.argv[1]) as f, open(sys.argv[2], "w") as g:
    for i, line in enumerate(f):
        g.write("%d\t%d\t%s" % (i, (i * m + 7) % n, line))
assert i == n - 1
