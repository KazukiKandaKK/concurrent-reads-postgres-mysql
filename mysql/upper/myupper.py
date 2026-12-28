#!/usr/bin/env python3
"""Rows fetched through the secondary index k (query "look" of mysql/myscan.py) on MySQL 9.7.4 with upper-private-mysql.patch.

What do 64 sessions on one table share on the way down the primary key index?
modes of innodb_btr_upper_private (sum): 1 root page from the thread's copy, 2 pages below the root too, 4 visit the shared
pages all the same (control), 8 index lock not taken, 16 the search is counted as in the released code
conditions: one | own<N> a table each | same<N> one table | far<N> one table, session j starts j/N of the way in;  -u<mode>
usage: myupper.py check | run <outfile.json> <passes> [first pass] [reps]
environment: as myscan.py, MODES (all) and FULL (modes that also get far<N> and one)
"""
import json
import os
import random
import statistics as st
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import myscan as m

MODES = [int(x) for x in os.environ.get("MODES", "16,0,8,1,2,3,11,7,15").split(",")]
FULL = [int(x) for x in os.environ.get("FULL", "16,0,11").split(",")]


def plan(p):
    base, n, P = (p * 13) % m.T, max(m.NS), {}

    def tab(j=0):
        return "s%02d" % ((base + j) % m.T + 1)
    for u in MODES:
        P["own%d-u%d" % (n, u)] = [m.sql("look", tab(j)) for j in range(n)]
        P["same%d-u%d" % (n, u)] = [m.sql("look", tab())] * n
        if u in FULL:
            P["one-u%d" % u] = [m.sql("look", tab())]
            P["far%d-u%d" % (n, u)] = [m.sql("look", tab(), j * m.ROWS["s"] // n) for j in range(n)]
    return P


def mode(u):
    m.admin("set global innodb_btr_upper_private = %d" % u)


def check():
    """Every mode returns the same rows; how many pages does one search ask the buffer pool for?"""
    seen, bad = set(), 0
    for t in ("s01", "s%02d" % m.T):
        for u in range(32):
            mode(u)
            a = m.status()
            r = m.admin("set optimizer_switch = 'mrr=off'; select count(*), sum(two), sum(id), sum(crc32(concat_ws(',', id, k, unique1, stringu1, string4))) from %s force index (k) where k >= 0" % t).strip()
            d = m.status()["Innodb_buffer_pool_read_requests"] - a["Innodb_buffer_pool_read_requests"]
            seen.add(r)
            bad += not r.startswith("%d\t" % m.ROWS["s"])
            print("%s mode %2d  %.3f page requests per row  %s" % (t, u, d / m.ROWS["s"], r.replace("\t", " ")))
    # single rows, ends of the key range, keys that do not exist
    probe = "; ".join("select %d, sum(two), sum(k), count(*) from s01 where id %s %d" % (i, op, i) for i in (-5, 0, 1, 777, m.ROWS["s"] - 1, m.ROWS["s"], 10**9) for op in ("=", "<", ">="))
    ends = set()
    for u in range(32):
        mode(u)
        ends.add(m.admin(probe))
    mode(16)
    print("CHECK DONE: %d different results over all modes (1 expected), %d with a wrong count, %d different results for the probes" % (len(seen), bad, len(ends)))
    return len(seen) == 1 and bad == 0 and len(ends) == 1


def run(out, passes, first, reps):
    m.admin("set global innodb_adaptive_hash_index = OFF")
    sw = m.admin("select @@version, @@innodb_adaptive_hash_index, @@innodb_buffer_pool_size").strip()
    print("server:", sw, flush=True)
    res = {"plan": "upper", "reps": reps, "tables": m.T, "ns": [max(m.NS)], "rows": m.ROWS, "server": sw, "modes": MODES,
           "started": time.strftime("%Y-%m-%d %H:%M:%S %z"), "statements": {}, "passes": {}}
    took = 0.0
    for p in range(first, first + passes):
        if m.UNTIL and time.time() + took > m.UNTIL:
            print("pass %d not started: it would end after the time limit" % p, flush=True)
            break
        t0, P = time.time(), plan(p)
        order = list(P)
        random.Random(p).shuffle(order)
        rec = res["passes"][str(p)] = {}
        for c in order:
            mode(int(c.split("-u")[1]))
            res["statements"][c] = P[c][-1]
            r = rec[c] = m.run(P[c], reps)
            med = [st.median(v[2:reps - 2] if reps > 5 else v[1:]) for v in r["ms"].values() if len(v) == reps]
            q = r["status"]["Innodb_buffer_pool_read_requests"] / (len(P[c]) * reps * m.ROWS["s"])
            print("%s pass %d %-11s %s %8.1f ms (%.1f to %.1f) answers %s reads %d requests per row %.2f" % (
                time.strftime("%H:%M:%S"), p, c, "ok" if r["ok"] else "FAILED", st.mean(med) if med else -1, min(med, default=-1),
                max(med, default=-1), ",".join(r["answers"])[:60], r["status"]["Innodb_buffer_pool_reads"], q), flush=True)
        took = time.time() - t0
        res["ended"] = time.strftime("%Y-%m-%d %H:%M:%S %z")
        with open(out + ".tmp", "w") as f:
            json.dump(res, f)
        os.replace(out + ".tmp", out)
        print("%s pass %d took %.0f s" % (time.strftime("%H:%M:%S"), p, took), flush=True)
    mode(16)
    print("MYUPPER DONE", flush=True)


if __name__ == "__main__":
    if sys.argv[1] == "check":
        sys.exit(0 if check() else 1)
    run(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]) if len(sys.argv) > 4 else 0, int(sys.argv[5]) if len(sys.argv) > 5 else 8)
