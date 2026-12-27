#!/usr/bin/env python3
"""Real English for the compression run.
  gen_book.py pool <out> <84.txt> <1342.txt> <2701.txt>     the three books as one line of ASCII
  gen_book.py rows <pool> <wisc file> <out> <bytes>         every row gets a window of the pool; 1 row in 100 has "needle"
Books: Project Gutenberg 84 (Frankenstein), 1342 (Pride and Prejudice), 2701 (Moby Dick), without the licence text.
The word needle itself (Moby Dick has it) becomes "nadirs", so that only the planted ones match."""
import random
import re
import sys

if sys.argv[1] == "pool":
    out = []
    for f in sys.argv[3:]:
        t = open(f, encoding="utf-8-sig").read()
        t = re.split(r"\*\*\* (?:START|END) OF[^\n]*\n", t)[1]
        t = t.translate({0x2018: "'", 0x2019: "'", 0x201c: '"', 0x201d: '"', 0x2014: "--"})
        out.append(re.sub(r"\s+", " ", t).replace("\\", "").encode("ascii", "ignore").decode().replace("needle", "nadirs"))
    open(sys.argv[2], "w").write(" ".join(out))
else:
    pool, L, r = open(sys.argv[2]).read(), int(sys.argv[5]), random.Random(2026)
    assert "needle" not in pool and "\t" not in pool and "\n" not in pool and "\\" not in pool
    with open(sys.argv[3]) as f, open(sys.argv[4], "w") as g:
        for i, line in enumerate(f):
            a = r.randrange(len(pool) - L)
            body = pool[a:a + L]
            if i % 100 == 50:
                b = r.randrange(L - 6)
                body = body[:b] + "needle" + body[b + 6:]
            g.write(line.rstrip("\n") + "\t" + body + "\n")
