#!/usr/bin/env python3
"""Counts the pages of an .ibd file (stdin) by type, and the index pages by index and level (0 = leaf)."""
import collections
import struct
import sys

T, L = collections.Counter(), collections.Counter()
NAME = {17855: "index", 24: "LOB first", 22: "LOB index", 23: "LOB data", 0: "unused"}
while True:
    b = sys.stdin.buffer.read(16384)
    if len(b) < 16384:
        break
    t = struct.unpack(">H", b[24:26])[0]
    T[NAME.get(t, "type %d" % t)] += 1
    if t == 17855:
        L[struct.unpack(">Q", b[66:74])[0], struct.unpack(">H", b[64:66])[0]] += 1
print(dict(T))
for (i, l), n in sorted(L.items()):
    print("index %d level %d: %d pages" % (i, l, n))
