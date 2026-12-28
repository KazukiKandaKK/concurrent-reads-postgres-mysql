#!/usr/bin/env python3
"""Does the server pick the secondary index by itself, and does the loss
stay when it does?  Default optimizer settings, no hints.  8 tables of 250,000 rows, 8 sessions, 5 rounds.
usage: choice.py mysql|pg [dir for a temporary directory]   writes results/choice-<engine>.json   (run from the top directory; data on tmpfs, container removed at the end)"""
import json, os, random, shutil, statistics as st, subprocess, sys, tempfile, time
E, W = sys.argv[1], tempfile.mkdtemp(prefix="choice-", dir=os.path.abspath(sys.argv[2]) if len(sys.argv) > 2 else None); N, T, C = 250000, 8, "crit_" + sys.argv[1]
os.makedirs("results", exist_ok=True); os.chmod(W, 0o777)
FR = {"all": N, "50%": N // 2, "20%": N // 5, "10%": N // 10, "5%": N // 20, "1%": N // 100, "100rows": 100, "1row": 1}
sh = lambda c, **k: subprocess.run(c, capture_output=True, text=True, **k)
CLI = ["mysql", "-uroot", "-N", "-B", "bench"] if E == "mysql" else ["psql", "-U", "postgres", "-qAtX"]
def q(s):
    r = sh(["docker", "exec", "-i", C] + CLI, input=s); assert r.returncode == 0 and "ERROR" not in r.stderr, r.stderr[:600]; return r.stdout
def stmt(t, n, force=False):
    lo = 0 if n == N else 40000 if n <= N // 2 else 0
    w = "k >= 0" if n == N else "k >= %d and k < %d" % (lo, lo + n)
    return "select sum(two) from %s%s where %s" % (t, " force index (k)" if force and E == "mysql" else "", w)
sh(["docker", "rm", "-f", "-v", C])
gen = os.path.abspath("scripts/gen_wisc.py")
sh(["python3", gen, str(N), W + "/w"], check=True); sh(["python3", "mysql/gen_rows.py", W + "/w", W + "/s.txt", str(N)], check=True); os.remove(W + "/w")
COLS = "id int not null, k int not null, unique1 int, unique2 int, two int, four int, ten int, twenty int, hundred int, thousand int, twothousand int, fivethous int, tenthous int, odd int, even int, stringu1 varchar(8), stringu2 varchar(8), string4 varchar(8)"
if E == "mysql":
    r = sh(["docker", "run", "-d", "--name", C, "--tmpfs", "/var/lib/mysql:size=1800m", "-v", W + ":/work", "-e", "MYSQL_ALLOW_EMPTY_PASSWORD=1", "-e", "MYSQL_DATABASE=bench", "mysql:8.4.13", "--innodb-buffer-pool-size=1G", "--innodb-redo-log-capacity=200M", "--secure-file-priv=/work", "--skip-log-bin"])
else:
    r = sh(["docker", "run", "-d", "--name", C, "--tmpfs", "/var/lib/postgresql:size=1800m", "--shm-size=1500m", "-v", W + ":/work", "-e", "POSTGRES_HOST_AUTH_METHOD=trust", "postgres:19.0", "-c", "shared_buffers=1GB", "-c", "jit=off", "-c", "max_parallel_workers_per_gather=0", "-c", "max_wal_size=600MB"])
assert r.returncode == 0, r.stderr
for _ in range(120):
    time.sleep(1); l = sh(["docker", "logs", C]); l = l.stdout + l.stderr
    if ("port: 3306" in l) if E == "mysql" else (l.count("ready to accept connections") >= 2): break
time.sleep(1)
try:
    for i in range(T):
        t = "s%d" % i
        if E == "mysql": q("create table %s (%s, primary key (id), key k (k)) character set latin1; load data infile '/work/s.txt' into table %s character set latin1; analyze table %s;" % (t, COLS, t, t))
        else: q("create table %s (%s, primary key (id));" % (t, COLS)); q("copy %s from '/work/s.txt';" % t); q("create index on %s (k);" % t); q("vacuum (freeze, analyze) %s;" % t)
    out = {"engine": q("select version()").strip(), "plans": {}, "t": {}}
    print(out["engine"])
    for n, c in FR.items():
        p = q("explain %s%s" % ("" if E == "mysql" else "", stmt("s0", c))).strip().replace("\\n", "\n").split("\n")
        out["plans"][n] = p; print("%-8s" % n, " | ".join(x.strip()[:95] for x in p[1:3]))
    cond = {}
    for n, c in FR.items():
        if n in ("all", "50%"): continue
        for k in ("one", "own", "same"): cond[n, k] = (c, False)
    if E == "mysql":
        for k in ("one", "own", "same"): cond["all-forced", k] = (N, True)
    LAPS = 6
    def run(n, k, base):
        c, f = cond[n, k]; reps = max(1, min(2000, 125000 // c)); ses = 1 if k == "one" else T; start = time.time() + 1.5
        for j in range(ses):
            s = stmt("s%d" % ((base + (j if k == "own" else 0)) % T), c, f) + ";\n"
            if E == "mysql":
                b = "do sleep(greatest(0, %f - unix_timestamp(sysdate(6))));\n" % start + ("set @a = sysdate(6);\n" + s * reps + "select concat('T ', timestampdiff(microsecond, @a, sysdate(6)));\n") * LAPS
            else:
                b = "select pg_sleep(greatest(0, %f - extract(epoch from clock_timestamp())));\n" % start + ("select clock_timestamp() as a \\gset\n" + s * reps + "select 'T ' || (extract(epoch from clock_timestamp() - :'a'::timestamptz) * 1e6)::bigint;\n") * LAPS
            open("%s/%d.sql" % (W, j), "w").write(b)
        cmd = " & ".join("%s < /work/%d.sql > /work/%d.out" % (" ".join(CLI), j, j) for j in range(ses)) + " & wait"
        r = sh(["docker", "exec", C, "bash", "-c", cmd]); assert not r.stderr, r.stderr[:300]
        v = []
        for j in range(ses):
            x = [int(l[2:]) / 1000 for l in open("%s/%d.out" % (W, j)) if l.startswith("T ")]; assert len(x) == LAPS; v.append(st.median(x[2:-1]))
        return st.mean(v) / reps
    for p in range(5):
        o = list(cond); random.Random(p).shuffle(o)
        for n, k in o: out["t"].setdefault("%s|%s" % (n, k), []).append(run(n, k, p))
    print("%-11s %10s %10s %10s  own/one  same/own (range over 5 rounds)" % ("ms per query", "one", "own8", "same8"))
    for n in dict.fromkeys(a for a, _ in cond):
        a, b, c = (out["t"]["%s|%s" % (n, k)] for k in ("one", "own", "same")); r = sorted(y / x for x, y in zip(b, c))
        print("%-11s %10.4f %10.4f %10.4f  %.2f     %.2f (%.2f-%.2f)" % (n, st.median(a), st.median(b), st.median(c), st.median(y / x for x, y in zip(a, b)), r[2], r[0], r[-1]))
    json.dump(out, open("results/choice-%s.json" % E, "w"))
finally:
    sh(["docker", "rm", "-f", "-v", C]); shutil.rmtree(W, ignore_errors=True)
