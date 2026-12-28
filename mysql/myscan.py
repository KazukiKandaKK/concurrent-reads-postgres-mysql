#!/usr/bin/env python3
"""1 to 64 sessions, each running the same MySQL statement over and over: on a table each or all on one table.

server and tables: mysql_up.sh.  Every statement goes through one whole table (or index), nothing is written.
  scan   s  sum of a column, the table read in primary key order (leaf page to leaf page)
  cover  s  the secondary index k read end to end, the table itself not touched
  look   s  the secondary index k read end to end, and for every row a search in the primary key index
  inrow  p  fetch 3,900 bytes stored in the row                (body like 'ab%')
  off    o  fetch 16,000 bytes stored outside the row          (body like 'ab%')
conditions: <query>-one, -own<N> a table each, -same<N> one table, all start at the same row,
            -far<N> (look, off) one table, session j starts j/N of the way in and wraps round
plans: main (all, server defaults) | ahi (look, adaptive hash index on) | nops (look, off; performance schema instruments off)
usage: myscan.py <plan> <outfile.json> <passes> [first pass] [reps]
environment: CONTAINER WORK TABLES NS UNTIL PMU ONLY ROWS_S ROWS_O
Times are measured in the session with sysdate(6) around the statement."""
import json
import os
import random
import statistics as st
import subprocess
import sys
import time
import uuid

E = os.environ.get
C, W, T = E("CONTAINER", "myscan"), E("WORK"), int(E("TABLES", "64"))
NS = [int(x) for x in E("NS", "2,8,16,32,64").split(",")]
REMOTE, MYU = E("REMOTE", "") == "1", E("MYU", "root")  # REMOTE: C is a client container, MYSQL_HOST and MYSQL_PWD set in it
UNTIL, PMU = float(E("UNTIL", "0")) or None, E("PMU", "")
ONLY = [x for x in E("ONLY", "").split(",") if x]
ROWS = {"s": int(E("RS", "250000")), "o": int(E("RO", "24576"))}
FORM = {"scan": "s", "cover": "s", "look": "s", "inrow": "p", "off": "o"}


def sql(q, t, far=None):
    if q == "scan":
        return "select sum(two) from %s" % t
    if q == "cover":
        return "select sum(k) from %s force index (k)" % t
    if q == "inrow":
        return "select count(*) from %s where body like 'ab%%'" % t
    if q == "look":
        one = "select sum(two) as x from %s force index (k) where k" % t
        return one + " >= 0" if not far else "select sum(x) from (%s >= %d union all %s < %d) z" % (one, far, one, far)
    one = "select count(*) as x from %s where body like 'ab%%'" % t
    return one if not far else "select sum(x) from (%s and id >= %d union all %s and id < %d) z" % (one, far, one, far)


def plan(name, p):
    base, big, P = (p * 13) % T, max(NS), {}
    few = [n for n in NS if n in (2, 8) or n == big]
    for q in {"main": FORM, "ahi": ("look",), "nops": ("look", "off")}[name]:
        f = FORM[q]

        def tab(j=0):
            return "%s%02d" % (f, (base + j) % T + 1)
        P[q + "-one"] = [sql(q, tab())]
        for n in (NS if q == "look" and name != "nops" else few if name == "main" else [big]):
            P["%s-own%d" % (q, n)] = [sql(q, tab(j)) for j in range(n)]
            P["%s-same%d" % (q, n)] = [sql(q, tab())] * n
            if q in ("look", "off") and n in few:
                P["%s-far%d" % (q, n)] = [sql(q, tab(), j * ROWS[f] // n) for j in range(n)]
    return {c: x for c, x in P.items() if not ONLY or c in ONLY}


def admin(s):
    r = subprocess.run(["docker", "exec", "-i", C, "mysql", "-u" + MYU, "-N", "-B", "bench"], input=s, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    return r.stdout


def status():
    want = ("Innodb_buffer_pool_reads", "Innodb_buffer_pool_read_requests", "Innodb_row_lock_waits", "Innodb_data_writes")
    d = dict(l.split("\t") for l in admin("show global status like 'Innodb_%'").splitlines())
    return {k: int(d.get(k, 0)) for k in want} if REMOTE else {k: int(d[k]) for k in want}


def run(stmts, reps):
    tag, n = "m_" + uuid.uuid4().hex[:12], len(stmts)
    before = status()
    start = time.time() + 1.0 + 0.015 * n
    for j, s in enumerate(stmts):
        text = "set optimizer_switch = 'mrr=off'; set innodb_parallel_read_threads = 1;\n"
        text += "do sleep(greatest(0, %f - unix_timestamp(sysdate(6))));\n" % start
        for _ in range(reps):
            text += "set @a = sysdate(6);\n%s;\nselect concat('T ', timestampdiff(microsecond, @a, sysdate(6)));\n" % s
        with open("%s/sql/%s.%d.sql" % (W, tag, j), "w") as f:
            f.write(text)
    cmd = ["docker", "exec", C, "bash", "/work/run.sh", tag, str(n)]
    if PMU:
        cmd = ["perf", "stat", "-a", "-x", ",", "-o", W + "/perf.txt", "-e", PMU, "--"] + cmd
    r = subprocess.run(cmd, capture_output=True, text=True)
    end, after = time.time(), status()
    ms, answers = {}, set()
    for j in range(n):
        with open("%s/out/%s.%d.out" % (W, tag, j)) as f:
            lines = f.read().split("\n")[:-1]
        ms[str(j)] = [int(l[2:]) / 1000 for l in lines if l.startswith("T ")]
        answers.update(l for l in lines if not l.startswith("T "))
        os.remove("%s/out/%s.%d.out" % (W, tag, j))
        os.remove("%s/sql/%s.%d.sql" % (W, tag, j))
    d = {k: after[k] - before[k] for k in after}
    ok = r.returncode == 0 and all(len(v) == reps for v in ms.values()) and len(answers) == 1 and d["Innodb_buffer_pool_reads"] == 0
    rec = {"ok": ok, "t": [round(start, 3), round(end, 3)], "ms": ms, "answers": sorted(answers)[:5], "status": d}
    if PMU:
        rec["pmu"] = {}
        with open(W + "/perf.txt") as f:
            for l in f:
                c = l.strip().split(",")
                if len(c) > 4 and c[0].isdigit():
                    rec["pmu"][c[2]] = [int(c[0]), float(c[4])]
    return rec


def main():
    name, out, passes = sys.argv[1], sys.argv[2], int(sys.argv[3])
    first = int(sys.argv[4]) if len(sys.argv) > 4 else 0
    reps = int(sys.argv[5]) if len(sys.argv) > 5 else 8
    assert not REMOTE or name == "main"
    if not REMOTE:
        admin("set global innodb_adaptive_hash_index = %s" % ("ON" if name == "ahi" else "OFF"))
    if name == "nops":
        admin("update performance_schema.setup_instruments set enabled = 'NO', timed = 'NO'; flush tables")
    sw = admin("select @@version, @@innodb_adaptive_hash_index, @@innodb_buffer_pool_size, (select count(*) from performance_schema.setup_instruments where enabled = 'YES')").strip()
    print("server:", sw, flush=True)
    res = {"plan": name, "reps": reps, "tables": T, "ns": NS, "rows": ROWS, "server": sw, "pmu": PMU,
           "started": time.strftime("%Y-%m-%d %H:%M:%S %z"), "statements": {}, "passes": {}}
    took = 0.0
    for p in range(first, first + passes):
        if UNTIL and time.time() + took > UNTIL:
            print("pass %d not started: it would end after the time limit" % p, flush=True)
            break
        t0, P = time.time(), plan(name, p)
        order = list(P)
        random.Random(p).shuffle(order)
        rec = res["passes"][str(p)] = {}
        for c in order:
            res["statements"][c] = P[c][-1]
            r = rec[c] = run(P[c], reps)
            med = [st.median(v[2:reps - 2] if reps > 5 else v[1:]) for v in r["ms"].values() if len(v) == reps]
            print("%s pass %d %-14s %s %8.1f ms (%.1f to %.1f) answers %s reads %d" % (
                time.strftime("%H:%M:%S"), p, c, "ok" if r["ok"] else "FAILED", st.mean(med) if med else -1, min(med, default=-1),
                max(med, default=-1), ",".join(r["answers"])[:60], r["status"]["Innodb_buffer_pool_reads"]), flush=True)
        took = time.time() - t0
        res["ended"] = time.strftime("%Y-%m-%d %H:%M:%S %z")
        with open(out + ".tmp", "w") as f:
            json.dump(res, f)
        os.replace(out + ".tmp", out)
        print("%s pass %d took %.0f s" % (time.strftime("%H:%M:%S"), p, took), flush=True)
    if name == "ahi":
        admin("set global innodb_adaptive_hash_index = OFF")
    print("MYSCAN DONE", name, flush=True)


if __name__ == "__main__":
    main()
