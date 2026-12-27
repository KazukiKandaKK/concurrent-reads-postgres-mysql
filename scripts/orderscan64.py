#!/usr/bin/env python3
"""1 to 64 serial scans side by side on a host with identical cores, with the block order changed per session.

Server: scripts/order64_up.sh (order/scan-order.patch), TABLES copies of one table (t01, t02, ...), all in
shared_buffers on 2 MB pages.  A condition is a list of sessions; each session runs the same statement REPS times
in a row, parallel query off, synchronize_seqscans off unless the condition says otherwise.  Durations are the
server's log lines.  A pass runs every condition once, in an order drawn with the pass number as the seed; the
table shared by the sessions changes with the pass, and "own" takes the N tables from that one on.

block orders (q = count or sum):
  own<N>    N different tables, usual order          same<N>  one table, usual order
  rot<N>    one table, groups of 1024 pages, session k rotated by k * 1024 / N
  runs<N>   one table, groups of 1024 pages cut into runs of 32; every session has its own order of the runs
  shuf<N>   one table, groups of 32 pages, every session has its own order of the pages
  one, one-rot, one-runs   a single scan in each order
plans:
  main      the above for every N in NS
  late      two scans, the second d ms late: one table (same), two tables both ways round (ab, ba); and
            arr<N>: N scans of one table that start at random times within ARRIVE ms, synchronize_seqscans on/off
  fine      the time of every page (4 laps): how close in time do the scans touch the same page?
usage: orderscan64.py <plan> <outfile.json> <passes> [first pass] [reps]
environment: CONTAINER, WORK (host directory mounted at /work), TRACE (host directory mounted at /tmp/scantrace),
             TABLES, NS, UNTIL (epoch seconds: no new pass that would end later), PMU (perf events, comma separated)
"""
import gzip
import json
import os
import random
import re
import statistics as st
import subprocess
import sys
import time
import uuid

C = os.environ.get("CONTAINER", "pgorder64")
W = os.environ["WORK"]
TR = os.environ["TRACE"]
T = int(os.environ.get("TABLES", "64"))
NS = [int(x) for x in os.environ.get("NS", "2,4,8,16,32,64").split(",")]
UNTIL = float(os.environ.get("UNTIL", "0")) or None
PMU = os.environ.get("PMU", "")
ARRIVE = float(os.environ.get("ARRIVE", "300"))
LATES = {"count": [float(x) for x in os.environ.get("LATE_COUNT", "30,100").split(",")],
         "sum": [float(x) for x in os.environ.get("LATE_SUM", "50,150").split(",")]}
Q = {"count": "select count(*) from %s", "sum": "select sum(unique1) from %s"}
GROUP, RUN = 1024, 32


def s(table, q, late=0.0, mode=0, key=0, group=32, run=1, trace=0, sync=False):
    return dict(table=table, q=q, late=late, mode=mode, key=key, group=group, run=run, trace=trace, sync=sync)


def plan(name, p):
    base = (p * 13) % T

    def tab(k=0):
        return "t%02d" % ((base + k) % T + 1)

    def rot(k, n, q, **kw):
        return s(tab(), q, mode=1, key=k * GROUP // n, group=GROUP, **kw)

    def runs(k, q, **kw):
        return s(tab(), q, mode=2, key=1000 * p + k + 1, group=GROUP, run=RUN, **kw)

    def shuf(k, q, **kw):
        return s(tab(), q, mode=2, key=1000 * p + k + 1, group=32, **kw)

    P = {}
    big = max(NS)
    for q in ("count", "sum"):
        if name == "main":
            tr = dict(trace=2048)
            P[q + "-one"] = [s(tab(), q, **tr)]
            P[q + "-one-rot"] = [rot(1, 2, q, **tr)]
            P[q + "-one-runs"] = [runs(0, q, **tr)]
            for n in NS:
                P["%s-own%d" % (q, n)] = [s(tab(k), q, **tr) for k in range(n)]
                P["%s-same%d" % (q, n)] = [s(tab(), q, **tr) for k in range(n)]
                P["%s-rot%d" % (q, n)] = [rot(k, n, q, **tr) for k in range(n)]
                P["%s-runs%d" % (q, n)] = [runs(k, q, **tr) for k in range(n)]
            for n in (min(NS), big):
                P["%s-shuf%d" % (q, n)] = [shuf(k, q, **tr) for k in range(n)]
        elif name == "late":
            tr = dict(trace=512)
            for d in LATES[q]:
                P["%s-same-late%g" % (q, d)] = [s(tab(), q, **tr), s(tab(), q, late=d, **tr)]
                P["%s-ab-late%g" % (q, d)] = [s(tab(), q, **tr), s(tab(1), q, late=d, **tr)]
                P["%s-ba-late%g" % (q, d)] = [s(tab(1), q, **tr), s(tab(), q, late=d, **tr)]
            r = random.Random(7000 + p)
            for n in sorted({min(8, big), big}):
                at = [r.uniform(0, ARRIVE) for _ in range(n)]
                P["%s-arr%d-off" % (q, n)] = [s(tab(), q, late=a) for a in at]
                P["%s-arr%d-on" % (q, n)] = [s(tab(), q, late=a, sync=True) for a in at]
                P["%s-arr%d-on-runs" % (q, n)] = [runs(k, q, late=a, sync=True) for k, a in enumerate(at)]
        elif name == "fine":
            tr = dict(trace=1)
            for n in (min(NS), big):
                P["%s-same%d" % (q, n)] = [s(tab(), q, **tr) for k in range(n)]
                P["%s-rot%d" % (q, n)] = [rot(k, n, q, **tr) for k in range(n)]
                P["%s-runs%d" % (q, n)] = [runs(k, q, **tr) for k in range(n)]
                P["%s-shuf%d" % (q, n)] = [shuf(k, q, **tr) for k in range(n)]
        else:
            raise SystemExit("unknown plan " + name)
    return P


def run(sessions, reps):
    tag = "t_" + uuid.uuid4().hex[:12]
    n = len(sessions)
    began = time.time()
    start = began + 1.0 + 0.015 * n
    for k, x in enumerate(sessions):
        sql = "set synchronize_seqscans = %s;\nset max_parallel_workers_per_gather = 0;\n" % ("on" if x["sync"] else "off")
        sql += ("set scan_order_mode = %(mode)d;\nset scan_order_group = %(group)d;\nset scan_order_key = %(key)d;\n"
                "set scan_order_run = %(run)d;\nset scan_trace_every = %(trace)d;\n" % x)
        sql += x.get("pre", "")  # more settings of one experiment (upper/upper64.py)
        sql += "set application_name = '%s_s%d';\n" % (tag, k)
        sql += "select pg_sleep(greatest(0, %f - extract(epoch from clock_timestamp())));\n" % (start + x["late"] / 1000.0)
        sql += "".join("/* %s s%d r%d */ %s;\n" % (tag, k, r, Q[x["q"]] % x["table"]) for r in range(reps))
        with open("%s/sql/%s.%d.sql" % (W, tag, k), "w") as f:
            f.write(sql)
    log = W + "/log/pg.log"
    offset = os.path.getsize(log)
    cmd = ["docker", "exec", "-u", "postgres", C, "bash", "/work/run.sh", tag, str(n)]
    if PMU:
        cmd = ["sudo", "perf", "stat", "-a", "-x", ",", "-o", W + "/perf.txt", "-e", PMU, "--"] + cmd
    r = subprocess.run(cmd, capture_output=True, text=True)
    pat = re.compile(r"duration: ([\d.]+) ms\s+statement: /\* %s s(\d+) r(\d+) \*/" % tag)
    per = {}
    for attempt in range(50):  # the log collector may be a moment behind
        with open(log, errors="backslashreplace") as f:
            f.seek(offset)
            per = {}
            for m in pat.finditer(f.read()):
                per.setdefault(int(m.group(2)), {})[int(m.group(3))] = float(m.group(1))
        if len(per) == n and all(len(v) == reps for v in per.values()):
            break
        time.sleep(0.1)
    answers = set()
    for k in range(n):
        path = "%s/out/%s.%d.out" % (W, tag, k)
        with open(path) as f:
            answers.update(f.read().split())
        os.remove(path)
        os.remove("%s/sql/%s.%d.sql" % (W, tag, k))
    failed = os.path.exists("%s/out/%s.fail" % (W, tag))
    ok = r.returncode == 0 and not failed and len(per) == n and all(len(v) == reps for v in per.values()) and len(answers) == 1
    rec = {"ok": ok, "t": [round(start, 3), round(time.time(), 3)], "table": sessions[0]["table"],
           "ms": {str(k): [v.get(i) for i in range(reps)] for k, v in sorted(per.items())}, "answers": sorted(answers)[:5]}
    if PMU:
        rec["pmu"] = {}
        with open(W + "/perf.txt") as f:
            for l in f:
                c = l.strip().split(",")
                if len(c) > 4 and c[0].isdigit():
                    rec["pmu"][c[2]] = [int(c[0]), float(c[4])]  # count, percent of the time it was counted
    traces = []
    if sessions[0]["trace"]:
        traces = ["%s/%s_s%d.txt" % (TR, tag, k) for k in range(n)]
    return rec, traces


def laps_of(path):
    with open(path) as f:
        return [[int(v) for v in l.split()] for l in f if l.strip()]


def main():
    name, out = sys.argv[1], sys.argv[2]
    passes = int(sys.argv[3])
    first = int(sys.argv[4]) if len(sys.argv) > 4 else 0
    reps = int(sys.argv[5]) if len(sys.argv) > 5 else 10
    res = {"plan": name, "reps": reps, "tables": T, "ns": NS, "group": GROUP, "run": RUN, "pmu": PMU, "arrive": ARRIVE,
           "started": time.strftime("%Y-%m-%d %H:%M:%S %z"), "passes": {}, "conditions": {}}
    tr = gzip.open("%s.p%d.trace.gz" % (out, first), "wt", compresslevel=5) if name != "fine" else None
    took = 0.0
    for p in range(first, first + passes):
        if UNTIL and time.time() + took > UNTIL:
            print("pass %d not started: it would end after the time limit" % p, flush=True)
            break
        t0 = time.time()
        P = plan(name, p)
        res["conditions"][str(p)] = {c: x if len(x) <= 2 else x[:2] + ["... %d sessions" % len(x)] for c, x in P.items()}
        order = list(P)
        random.Random(p).shuffle(order)
        rec = res["passes"][str(p)] = {}
        for c in order:
            r, files = run(P[c], reps)
            rec[c] = r
            extra = ""
            if files and name == "fine":
                import touch64
                r["touch"] = touch64.measure(files, P[c])
                extra = "  touch " + json.dumps(r["touch"]["mean"])
            elif files and tr is not None:
                laps = [laps_of(f) for f in files]
                zero = min(l[0][2] for l in laps)
                spread = max(l[0][2] - x["late"] * 1e6 for l, x in zip(laps, P[c])) - min(l[0][2] - x["late"] * 1e6 for l, x in zip(laps, P[c]))
                r["spread_ms"] = round(spread / 1e6, 2)
                for k, l3 in enumerate(laps):
                    # per lap: every, blocks, start (us since the first page of the run), then the steps to the next times (us)
                    tr.write(json.dumps({"pass": p, "cond": c, "s": k, "laps": [
                        [l[0], l[1], (l[2] - zero) // 1000] + [(b - zero) // 1000 - (a - zero) // 1000 for a, b in zip(l[2:], l[3:])]
                        for l in l3]}, separators=(",", ":")) + "\n")
            for f in files:
                os.remove(f)
            med = [st.median(v[2:reps - 2] if reps > 5 else v[1:]) for v in r["ms"].values() if None not in v]
            print("%s pass %d %-22s %s  %7.1f ms (%.1f to %.1f)  spread %s  answers %s%s" % (
                time.strftime("%H:%M:%S"), p, c, "ok" if r["ok"] else "FAILED", st.mean(med) if med else -1, min(med, default=-1),
                max(med, default=-1), r.get("spread_ms"), ",".join(r["answers"]), extra), flush=True)
        took = time.time() - t0
        res["ended"] = time.strftime("%Y-%m-%d %H:%M:%S %z")
        with open(out + ".tmp", "w") as f:
            json.dump(res, f)
        os.replace(out + ".tmp", out)
        print("%s pass %d took %.0f s" % (time.strftime("%H:%M:%S"), p, took), flush=True)
    if tr is not None:
        tr.close()
    print("ORDERSCAN64 DONE", name, flush=True)


if __name__ == "__main__":
    main()
