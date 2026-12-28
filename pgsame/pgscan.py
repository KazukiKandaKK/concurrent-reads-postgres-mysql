#!/usr/bin/env python3
"""mysql/myscan.py for PostgreSQL: the same rows, the same questions, the same way of measuring.

server and tables: pgsame_up.sh.  Nothing is written, one process per session (no parallel workers).
  scan   s  sum of a column, the whole table               cover  s  index k alone, end to end (index-only scan)
  look   s  index k end to end, the row fetched for every entry (index scan)
  inrow  p  3,900 bytes, not compressed (body like 'ab%')  inlz   z  the same text with the default compression
  off    o  16,000 bytes, not compressed
conditions: <query>-one, -own<N>, -same<N>, -far<N> (look, inrow, off) as in myscan.py
usage: pgscan.py main <outfile.json> <passes> [first pass] [reps]      environment: CONTAINER WORK TABLES NS UNTIL ONLY RS RP RO
Times come from \\timing in psql."""
import json
import os
import random
import statistics as st
import subprocess
import sys
import time
import uuid

E = os.environ.get
C, W, T = E("CONTAINER", "pgsame"), E("WORK"), int(E("TABLES", "64"))
NS = [int(x) for x in E("NS", "2,8,16,32,64").split(",")]
UNTIL = float(E("UNTIL", "0")) or None
ONLY = [x for x in E("ONLY", "").split(",") if x]
ROWS = {"s": int(E("RS", "250000")), "p": int(E("RP", "49152")), "o": int(E("RO", "24576"))}
FORM = {"scan": "s", "cover": "s", "look": "s", "inrow": "p", "inlz": "z", "off": "o"}
SET = "set max_parallel_workers_per_gather = 0; set enable_bitmapscan = off;"


def sql(q, t, far=None):
    if q == "scan":
        return "select sum(two) from %s" % t
    if q == "cover":
        return "select sum(k) from %s where k >= 0" % t
    if q == "look":
        one = "select sum(two) as x from %s where k" % t
        return one + " >= 0" if not far else "select sum(x) from (%s >= %d union all %s < %d) z" % (one, far, one, far)
    one = "select count(*) as x from %s where body like 'ab%%'" % t
    if not far:
        return one
    # by page, so that the second half is a TID range scan and no index is used
    return "select sum(x) from (%s and ctid >= '(%d,0)' union all %s and ctid < '(%d,0)') z" % (one, far, one, far)


def plan(p):
    base, big, P = (p * 13) % T, max(NS), {}
    few = [n for n in NS if n in (2, 8) or n == big]
    pages = json.loads(admin("select json_object_agg(relname, relpages) from pg_class where relname in ('p01', 'o01')"))
    for q, f in FORM.items():
        def tab(j=0):
            return "%s%02d" % (f, (base + j) % T + 1)
        P[q + "-one"] = [sql(q, tab())]
        for n in (NS if q in ("look", "inrow") else few):
            P["%s-own%d" % (q, n)] = [sql(q, tab(j)) for j in range(n)]
            P["%s-same%d" % (q, n)] = [sql(q, tab())] * n
            if q in ("look", "inrow", "off") and n in few:
                size = ROWS["s"] if q == "look" else pages[f + "01"]
                P["%s-far%d" % (q, n)] = [sql(q, tab(), j * size // n) for j in range(n)]
    return {c: x for c, x in P.items() if not ONLY or c in ONLY}


def admin(s):
    r = subprocess.run(["docker", "exec", "-u", "postgres", C, "psql", "-X", "-At", "-v", "ON_ERROR_STOP=1", "-d", "bench", "-c", s], capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    return r.stdout.strip()


def reads():
    return int(admin("select blks_read from pg_stat_database where datname = 'bench'"))


def run(c, stmts, reps):
    tag, n = "p_" + uuid.uuid4().hex[:12], len(stmts)
    before = reads()
    start = time.time() + 1.0 + 0.015 * n
    for j, s in enumerate(stmts):
        text = SET + ("set enable_seqscan = off;" if c.split("-")[0] in ("look", "cover") else "")
        text += "\nselect pg_sleep(greatest(0, %f - extract(epoch from clock_timestamp())));\n\\timing on\n" % start + (s + ";\n") * reps
        with open("%s/sql/%s.%d.sql" % (W, tag, j), "w") as f:
            f.write(text)
    r = subprocess.run(["docker", "exec", "-u", "postgres", C, "bash", "/work/run.sh", tag, str(n)], capture_output=True, text=True)
    end, d = time.time(), reads() - before
    ms, answers = {}, set()
    for j in range(n):
        with open("%s/out/%s.%d.out" % (W, tag, j)) as f:
            lines = [x for x in f.read().split("\n") if x]
        ms[str(j)] = [float(x.split()[1]) for x in lines if x.startswith("Time:")]
        answers.update(x for x in lines if not x.startswith("Time:"))
        os.remove("%s/out/%s.%d.out" % (W, tag, j))
        os.remove("%s/sql/%s.%d.sql" % (W, tag, j))
    ok = r.returncode == 0 and all(len(v) == reps for v in ms.values()) and len(answers) == 1 and d == 0
    return {"ok": ok, "t": [round(start, 3), round(end, 3)], "ms": ms, "answers": sorted(answers)[:5], "status": {"reads": d}}


def main():
    out, passes = sys.argv[2], int(sys.argv[3])
    first = int(sys.argv[4]) if len(sys.argv) > 4 else 0
    reps = int(sys.argv[5]) if len(sys.argv) > 5 else 8
    sw = admin("select version()")
    print("server:", sw, flush=True)
    res = {"plan": "main", "reps": reps, "tables": T, "ns": NS, "rows": ROWS, "server": sw, "started": time.strftime("%Y-%m-%d %H:%M:%S %z"), "statements": {}, "passes": {}}
    warm = " ".join("select count(*), sum(two), sum(k) from %s%02d;" % (f, j + 1) for f in "spzo" for j in range(T))
    admin(warm)
    for q in FORM:  # the catalog pages the statements need, not recorded
        run(q + "-warm", [sql(q, "%s01" % FORM[q])], 2)
    took = 0.0
    for p in range(first, first + passes):
        if UNTIL and time.time() + took > UNTIL:
            print("pass %d not started: it would end after the time limit" % p, flush=True)
            break
        t0, P = time.time(), plan(p)
        order = list(P)
        random.Random(p).shuffle(order)
        rec = res["passes"][str(p)] = {}
        for c in order:
            res["statements"][c] = P[c][-1]
            r = rec[c] = run(c, P[c], reps)
            med = [st.median(v[2:reps - 2] if reps > 5 else v[1:]) for v in r["ms"].values() if len(v) == reps]
            print("%s pass %d %-14s %s %8.1f ms (%.1f to %.1f) answers %s reads %d" % (
                time.strftime("%H:%M:%S"), p, c, "ok" if r["ok"] else "FAILED", st.mean(med) if med else -1, min(med, default=-1),
                max(med, default=-1), ",".join(r["answers"])[:60], r["status"]["reads"]), flush=True)
        took = time.time() - t0
        res["ended"] = time.strftime("%Y-%m-%d %H:%M:%S %z")
        with open(out + ".tmp", "w") as f:
            json.dump(res, f)
        os.replace(out + ".tmp", out)
        print("%s pass %d took %.0f s" % (time.strftime("%H:%M:%S"), p, took), flush=True)
    print("PGSCAN DONE", flush=True)


if __name__ == "__main__":
    main()
