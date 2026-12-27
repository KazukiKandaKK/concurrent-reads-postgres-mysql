#!/usr/bin/env python3
"""Write a Wisconsin-style table as tab-separated text for COPY.

Same 16 columns as onek/tenk1 in the PostgreSQL regression tests (Postgres95 1.09 ships onek),
scaled to N rows, with the tenk1 definitions (hundred = unique1 % 100, odd = hundred * 2, ...).
unique1 is a seeded random permutation of 0..N-1, unique2 is 0..N-1 in file order.
Strings use onek's 6-letter encoding (unique1 = 147 -> "RFAAAA").

usage: gen_wisc.py <rows> <out> [seed]
"""
import random
import sys


def enc(n):
    out = []
    for _ in range(6):
        out.append(chr(ord("A") + n % 26))
        n //= 26
    return "".join(out)


def main():
    n = int(sys.argv[1])
    path = sys.argv[2]
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1996
    perm = list(range(n))
    random.Random(seed).shuffle(perm)
    s4 = ("AAAAxx", "HHHHxx", "OOOOxx", "VVVVxx")
    with open(path, "w") as f:
        for u2, u1 in enumerate(perm):
            h = u1 % 100
            f.write("%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%s\t%s\t%s\n" % (
                u1, u2, u1 % 2, u1 % 4, u1 % 10, u1 % 20, h, u1 % 1000, u1 % 2000,
                u1 % 5000, u1 % 10000, h * 2, h * 2 + 1, enc(u1), enc(u2), s4[u2 % 4]))


if __name__ == "__main__":
    main()
