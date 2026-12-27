#!/usr/bin/env python3
"""The rows of gen_wisc.py with a 17th column: 3,900 bytes of made-up lower-case words, different in every row.
One row in 100 has the word "needle" somewhere in it; the vocabulary cannot produce it otherwise (no word has "dl").
usage: gen_body.py <wisc file> <out> [bytes, default 3900]"""
import random
import sys

r = random.Random(2026)
L = int(sys.argv[3]) if len(sys.argv) > 3 else 3900
letters = "etaoinshrdlucmfwypvbgkjqxz"
weight = [127, 91, 82, 75, 70, 67, 63, 61, 60, 43, 40, 28, 28, 24, 24, 24, 20, 19, 10, 15, 20, 8, 2, 1, 2, 1]
words = ["".join(r.choices(letters, weight, k=r.randint(2, 10))) for _ in range(5000)]
words = [w for w in words if "dl" not in w]
pool = " ".join(r.choices(words, k=800000))  # about 5 MB; every row is a window of it
assert "needle" not in pool
with open(sys.argv[1]) as f, open(sys.argv[2], "w") as g:
    for i, line in enumerate(f):
        a = r.randrange(len(pool) - L)
        body = pool[a:a + L]
        if i % 100 == 50:
            b = r.randrange(L - 6)
            body = body[:b] + "needle" + body[b + 6:]
        # no blank at the ends, so that nothing depends on trimming
        g.write(line.rstrip("\n") + "\t" + body.replace(" ", "a", 1 if body[0] == " " else 0) + "\n")
