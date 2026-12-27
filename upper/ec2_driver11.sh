#!/bin/bash
# 64 cores: scans that fetch TOASTed text, own block orders with and without private copies of the upper index pages
# (both64.py): does the order help once the upper pages are out of the way?
# Runs as root there; on a small machine with small values as a rehearsal.  Last line "ALL DONE".
set -u
cd "$(dirname "$0")/.."
: "${O:=results/ec2k}" "${WORK:=$HOME/pgwork}" "${TRACE:=/dev/shm/scantrace}" "${TABLES:=64}" "${NS:=2,8,64}" "${REPS:=8}"
: "${PASS1:=5}" "${PERF:=1}" "${PERFDATA:=$HOME/perfdata}" "${MAIN1:=31}"
T0=$(date +%s)
export O WORK TRACE TABLES NS CONTAINER=pgupper64
mkdir -p "$O"
step() { echo "$(date -u +%H:%M:%SZ) $*"; }
up() { L="$O/up-$1-${HALF:-}.out"; bash upper/upper64_up.sh $1 > "$L" 2>&1 && step "$1 ${HALF:-}: $(tail -1 "$L")" || { step "$1 ${HALF:-} FAILED: $(tail -2 "$L" | tr '\n' ' ')"; step "BATCH STOPPED"; exit 1; }; }
scan() {  # <half> <passes> <minutes>
  UNTIL=$(( $(date +%s) + $3 * 60 )) python3 upper/both64.py $1 "$O/$1.json" $2 0 $REPS > "$O/$1.out" 2>&1 || step "RUN FAILED $1"
  step "$1: $(grep -c ' ok ' "$O/$1.out") ok, $(grep -c FAILED "$O/$1.out") failed; $(tail -1 "$O/$1.out")"
}
{ uname -a; lscpu; numactl -H; head -3 /proc/meminfo; df -h /; T=$(curl -s -m 3 -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60') && curl -s -m 3 -H "X-aws-ec2-metadata-token: $T" http://169.254.169.254/latest/meta-data/instance-type; } > "$O/host.txt" 2>&1
export PMU=
if [ $PERF = 1 ]; then
  sysctl -w kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0 > /dev/null; tar xzf upper/thin/pg.tgz -C /
  command -v perf > /dev/null || DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y linux-tools-aws linux-tools-common > "$O/perf-install.txt" 2>&1
  step "$(perf --version 2>&1)"; PMU=cycles,instructions,l2d_cache_refill,stall_backend_mem,l1d_cache_refill
fi
up image
up load; up start; scan both $PASS1 $MAIN1
if [ $PERF = 1 ]; then
  mkdir -p "$PERFDATA"
  for c in e-own64-p3 e-same64-p3 e-runs64-p3 e-wide64-p3 e-far64-p3 e-runs64-p0; do
    PMU= ONLY=$c perf record -a -g -F 299 -e cycles -o "$PERFDATA/$c.data" -- python3 upper/both64.py both "$O/perf-$c.json" 1 0 6 > "$O/perf-$c.out" 2>&1
    perf report -f -i "$PERFDATA/$c.data" --comm postgres --no-children -g none --sort symbol --stdio 2>/dev/null | grep -v '^#' | grep . | head -60 > "$O/perf-$c.sym.txt"
    perf report -f -i "$PERFDATA/$c.data" --comm postgres --no-children -g caller,0.5,callee,function,percent --max-stack 12 --sort symbol --stdio 2>/dev/null | grep -v '^#' | head -400 > "$O/perf-$c.callers.txt"
    step "perf $c: $(wc -l < "$O/perf-$c.sym.txt") functions, $(grep -c ' ok ' "$O/perf-$c.out") ok"
  done
fi
up drop
df -h / | tail -1 >> "$O/host.txt"; uptime >> "$O/host.txt"
step "ALL DONE"
