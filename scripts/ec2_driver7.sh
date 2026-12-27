#!/bin/bash
# 64 cores (c8g.16xlarge), sixth instance batch: do the results of results/ec2f (scans of one table that walk together
# lose; with a reading order of their own they gain) hold when the queries work on text?  Conditions: scripts/textscan64.py.
#   half A  the tables of results/ec2f (order64_up.sh): count(*), length and LIKE on a 6-letter column
#   half B  3,900 bytes of text per row, in the row (p) or in the TOAST table (x) (text64_up.sh)
# Each half: load, start, check, main (until its minutes are used), perf of single conditions.
# On the instance it runs as root.  On a small machine with small values as a rehearsal (no perf).  Last line "ALL DONE".
set -u
cd "$(dirname "$0")/.."
: "${PHASES:=machine perfsetup imageA loadA startA checkA mainA perfA dropA loadB startB checkB mainB perfB}"
: "${O:=results/ec2g}" "${WORK:=$HOME/pgwork}" "${TRACE:=/dev/shm/scantrace}" "${TABLES:=64}" "${NS:=2,8,64}"
: "${PASSA:=6}" "${PASSB:=6}" "${REPS:=10}" "${MINA:=22}" "${MINB:=30}" "${PERFDATA:=$HOME/perfdata}"
: "${PERFA:=like-own64 like-same64 like-runs64}" "${PERFB:=xhead-own64 xhead-same64 xhead-runs64 xhead-far64 xlike-same64 plike-same64 plike-runs64}"
export O WORK TRACE TABLES NS
mkdir -p "$O"
step() { echo "$(date -u +%H:%M:%SZ) $*"; }
has() { case " $PHASES " in *" $1 "*) return 0 ;; esac; return 1; }
up() {  # <script> <verb> <letter>
  OK=1; bash scripts/$1 $2 > "$O/up-$2$3.out" 2>&1 || OK=0
  [ $OK = 1 ] && step "$2$3: $(tail -1 "$O/up-$2$3.out")" || { step "$2$3 FAILED: $(tail -2 "$O/up-$2$3.out" | tr '\n' ' ')"; step "BATCH STOPPED"; exit 1; }
}
scan() {  # <name> <plan> <passes> <first> <reps>
  python3 scripts/textscan64.py $2 "$O/$1.json" $3 $4 $5 > "$O/$1.out" 2>&1 || step "RUN FAILED $1: $(tail -1 "$O/$1.out")"
  step "$1: $(grep -c ' ok ' "$O/$1.out") ok, $(grep -c FAILED "$O/$1.out") failed; $(tail -1 "$O/$1.out")"
}
perfrun() {  # <plan> <conditions>: one run each under perf record (cycles, call graph), reports of the postgres processes
  local plan=$1 c; shift
  mkdir -p "$PERFDATA"
  for c in "$@"; do
    PMU= ONLY=$c perf record -a -g -F 299 -e cycles -o "$PERFDATA/$c.data" -- python3 scripts/textscan64.py $plan "$O/perf-$c.json" 1 0 6 > "$O/perf-$c.out" 2>&1
    perf report -f -i "$PERFDATA/$c.data" --comm postgres --no-children -g none --sort symbol --stdio 2>/dev/null | grep -v '^#' | grep . | head -60 > "$O/perf-$c.sym.txt"
    perf report -f -i "$PERFDATA/$c.data" --comm postgres --no-children -g caller,0.5,callee,function,percent --max-stack 12 --sort symbol --stdio 2>/dev/null | grep -v '^#' | head -400 > "$O/perf-$c.callers.txt"
    step "perf $c: $(wc -l < "$O/perf-$c.sym.txt") functions, $(grep -c ' ok ' "$O/perf-$c.out") ok"
  done
}

if has machine; then
  { uname -a; lscpu 2>/dev/null; numactl -H 2>/dev/null; head -3 /proc/meminfo 2>/dev/null; python3 --version; docker version --format 'docker {{.Server.Version}}'; df -h /
    echo "THP: $(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null)"
    T=$(curl -s -m 3 -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' 2>/dev/null) \
      && for k in instance-type placement/availability-zone ami-id; do echo "$k: $(curl -s -m 3 -H "X-aws-ec2-metadata-token: $T" http://169.254.169.254/latest/meta-data/$k)"; done
  } > "$O/host.txt" 2>&1
  step "machine: $(grep -E '^CPU\(s\)' "$O/host.txt" | tr -s ' ') $(grep instance-type "$O/host.txt")"
fi
if has perfsetup; then
  # the five events that count on this machine (results/ec2f/pmu-events.txt); the build for perf to read symbols from
  sysctl -w kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0 > "$O/perfsetup.txt" 2>&1
  echo "cycles,instructions,l2d_cache_refill,stall_backend_mem,l1d_cache_refill" > "$O/pmu-events.txt"
  perf stat -a -x , -e "$(cat "$O/pmu-events.txt")" -- sleep 0.2 >> "$O/perfsetup.txt" 2>&1
  tar xzf order/thin/pg.tgz -C / && sha256sum /pg/bin/postgres >> "$O/perfsetup.txt"
  step "perfsetup: $(grep -c -E '^[1-9]' "$O/perfsetup.txt") lines, $(tail -1 "$O/perfsetup.txt" | cut -c 1-12)"
fi
PMU=$(cat "$O/pmu-events.txt" 2>/dev/null || true); export PMU

export CONTAINER=pgorder64
has imageA && up order64_up.sh image A
has loadA && up order64_up.sh load A
has startA && up order64_up.sh start A
has checkA && up order64_up.sh check A
has mainA && UNTIL=$(( $(date +%s) + MINA * 60 )) scan mainA short $PASSA 0 $REPS
has perfA && perfrun short $PERFA
has dropA && { bash scripts/order64_up.sh down > "$O/up-downA.out" 2>&1; docker rm -f -v $CONTAINER > /dev/null; docker volume rm -f ${CONTAINER}data > /dev/null; step "dropA: $(df -h / | tail -1 | awk '{print $4}') free"; }

export CONTAINER=pgtext64
has loadB && up text64_up.sh load B
has startB && up text64_up.sh start B
has checkB && up text64_up.sh check B
has mainB && UNTIL=$(( $(date +%s) + MINB * 60 )) scan mainB long $PASSB 0 $REPS
has perfB && perfrun long $PERFB
uptime >> "$O/host.txt"
step "ALL DONE"
