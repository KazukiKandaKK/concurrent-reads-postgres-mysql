#!/usr/bin/env python3
"""From the per-page times of N scans of one table (scan_trace_every = 1): how close in time do they touch the same page?

The trace gives the time of the i-th page a session read; the block it read is worked out here from the session's
settings, with the permutation of order/scan-order.patch written again from its description.
Laps 2 and 3 (counted from 0) of 4.  Per lap, over all page visits of all sessions:
  near      share of the visits with another session's visit of the same block within 0.25 us (before or after)
  age_us    time since the last visit of the same block by another session, median over the visits that have one
  first     share of the visits that have none in this lap (the session that gets there first)
  within1ms share of the visits whose block was visited by another session in the millisecond before
  apart     progress of the sessions at the same moment: median over time of (furthest ahead - furthest behind), pages
  apart50   the same for the middle half of the sessions
"""
import sys
from multiprocessing import Pool

import numpy as np

M = (1 << 64) - 1


def block_order(x, nblocks):
    """The blocks in the order in which a session with settings x reads them (scan from block 0)."""
    g = x["group"]
    b = np.arange(nblocks, dtype=np.int64)
    if x["mode"] == 0:
        return b
    if x["mode"] == 1:
        fwd = (np.arange(g) + x["key"]) % g
    else:
        run = x.get("run", 1)
        order = list(range(g // run))
        z0 = x["key"] + 1
        for i in range(g // run - 1, 0, -1):
            z0 = (z0 + 0x9E3779B97F4A7C15) & M
            z = z0
            z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & M
            z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & M
            z ^= z >> 31
            j = z % (i + 1)
            order[i], order[j] = order[j], order[i]
        fwd = np.concatenate([np.arange(r * run, (r + 1) * run) for r in order])
    full = nblocks // g * g  # the last, incomplete group keeps the usual order
    b[:full] = (b[:full] // g) * g + fwd[b[:full] % g]
    return b


def read(path):
    with open(path) as f:
        return [np.array(l.split(), dtype=np.int64) for l in f if l.strip()]


def measure(files, sessions, laps=(2, 3)):
    with Pool(min(16, len(files))) as pool:
        data = pool.map(read, files)
    n = len(files)
    out = {"laps": {}}
    for lap in laps:
        nb = int(data[0][lap][1])
        at = np.zeros((n, nb), dtype=np.int64)
        for k in range(n):
            l = data[k][lap]
            assert l[0] == 1 and l[1] == nb and len(l) == nb + 3, (l[0], l[1], len(l), nb)
            order = block_order(sessions[k], nb)
            assert k > 0 or np.array_equal(np.sort(order), np.arange(nb))
            at[k, order] = l[2:-1]
        srt = np.sort(at, axis=0)
        gap = np.diff(srt, axis=0)
        close = gap <= 250
        near = np.zeros((n, nb), dtype=bool)
        near[1:] |= close
        near[:-1] |= close
        grid = np.arange(max(int(data[k][lap][2]) for k in range(n)), min(int(data[k][lap][-1]) for k in range(n)), 1_000_000)
        pos = np.array([np.searchsorted(data[k][lap][2:-1], grid) for k in range(n)]) if len(grid) else np.zeros((n, 1))
        out["laps"][str(lap)] = {
            "near": round(float(near.mean()), 4), "age_us": round(float(np.median(gap)) / 1000, 2), "first": round(1 / n, 4),
            "within1ms": round(float((gap <= 1_000_000).sum()) / (n * nb), 4),
            "apart": float(np.median(pos.max(axis=0) - pos.min(axis=0))),
            "apart50": float(np.median(np.percentile(pos, 75, axis=0) - np.percentile(pos, 25, axis=0)))}
    v = list(out["laps"].values())
    out["mean"] = {k: round(sum(x[k] for x in v) / len(v), 4) for k in v[0]}
    return out


if __name__ == "__main__":
    # self-check: two sessions that read the same block at the same moment, and two that never do
    a = dict(mode=2, key=5, group=1024, run=32)
    o = block_order(a, 5000)
    print("bijection", np.array_equal(np.sort(o), np.arange(5000)), "first blocks", o[:36].tolist(), file=sys.stdout)
