#!/bin/bash
# 64 cores: is the loss of results/ec2g (64 scans of one table with TOASTed text) still there when the text is compressed,
# as PostgreSQL 19 does by default?  Same English text not compressed / pglz / lz4 (compress64.py).
# Runs as root there; on a small machine with small values as a rehearsal.  Last line "ALL DONE".
set -u
cd "$(dirname "$0")/.."
: "${O:=results/ec2i}" "${WORK:=$HOME/pgwork}" "${TRACE:=/dev/shm/scantrace}" "${TABLES:=64}" "${NS:=2,8,16,32,64}" "${REPS:=8}"
: "${PASS1:=4}" "${PASS2:=4}" "${PERF:=1}" "${PERFDATA:=$HOME/perfdata}" "${MAIN1:=24}" "${MAIN2:=8}" "${LIMIT:=60}"
T0=$(date +%s)
export O WORK TRACE TABLES NS CONTAINER=pgcomp64
mkdir -p "$O"
step() { echo "$(date -u +%H:%M:%SZ) $*"; }
up() { L="$O/up-$1-${HALF:-}.out"; bash compress/compress64_up.sh $1 > "$L" 2>&1 && step "$1 ${HALF:-}: $(tail -1 "$L")" || { step "$1 ${HALF:-} FAILED: $(tail -2 "$L" | tr '\n' ' ')"; step "BATCH STOPPED"; exit 1; }; }
scan() {  # <half> <passes> <minutes>
  UNTIL=$(( $(date +%s) + $3 * 60 )) python3 compress/compress64.py $1 "$O/$1.json" $2 0 $REPS > "$O/$1.out" 2>&1 || step "RUN FAILED $1"
  step "$1: $(grep -c ' ok ' "$O/$1.out") ok, $(grep -c FAILED "$O/$1.out") failed; $(tail -1 "$O/$1.out")"
}
{ uname -a; lscpu; numactl -H; head -3 /proc/meminfo; df -h /; T=$(curl -s -m 3 -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60') && curl -s -m 3 -H "X-aws-ec2-metadata-token: $T" http://169.254.169.254/latest/meta-data/instance-type; } > "$O/host.txt" 2>&1
export PMU=
if [ $PERF = 1 ]; then
  sysctl -w kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0 > /dev/null; tar xzf compress/thin/pg.tgz -C /
  command -v perf > /dev/null || DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y linux-tools-aws linux-tools-common > "$O/perf-install.txt" 2>&1
  step "$(perf --version 2>&1)"; PMU=cycles,instructions,l2d_cache_refill,stall_backend_mem,l1d_cache_refill
fi
up image
export HALF=short
up load; up start; scan short $PASS1 $MAIN1
if [ $PERF = 1 ]; then
  mkdir -p "$PERFDATA"
  for c in ehead-same64 ghead-same64 lhead-same64 lhead-own64 llike-same64; do
    PMU= ONLY=$c perf record -a -g -F 299 -e cycles -o "$PERFDATA/$c.data" -- python3 compress/compress64.py short "$O/perf-$c.json" 1 0 6 > "$O/perf-$c.out" 2>&1
    perf report -f -i "$PERFDATA/$c.data" --comm postgres --no-children -g none --sort symbol --stdio 2>/dev/null | grep -v '^#' | grep . | head -60 > "$O/perf-$c.sym.txt"
    perf report -f -i "$PERFDATA/$c.data" --comm postgres --no-children -g caller,0.5,callee,function,percent --max-stack 12 --sort symbol --stdio 2>/dev/null | grep -v '^#' | head -400 > "$O/perf-$c.callers.txt"
    step "perf $c: $(wc -l < "$O/perf-$c.sym.txt") functions, $(grep -c ' ok ' "$O/perf-$c.out") ok"
  done
fi
up drop
# the second half (longer texts) only when it still fits: it needs about 13 minutes
if [ $(( ($(date +%s) - T0) / 60 + 13 )) -le $LIMIT ]; then
  export HALF=long
  up load; up start; scan long $PASS2 $MAIN2; up drop
else step "second half left out: $(( ($(date +%s) - T0) / 60 )) minutes used"; fi
df -h / | tail -1 >> "$O/host.txt"; uptime >> "$O/host.txt"
step "ALL DONE"
