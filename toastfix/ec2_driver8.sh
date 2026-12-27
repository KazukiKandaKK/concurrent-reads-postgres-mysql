#!/bin/bash
# 64 cores: how much of the 6-fold loss of results/ec2g (64 scans of one table with TOASTed text) goes away with the two
# upstream patches?  Turns: <build>:<passes>; pass numbers go on over the turns.  Runs as root there; on a small machine with
# small values as a rehearsal.  Last line "ALL DONE".
set -u
cd "$(dirname "$0")/.."
: "${O:=results/ec2h}" "${WORK:=$HOME/pgwork}" "${TRACE:=/dev/shm/scantrace}" "${TABLES:=64}" "${NS:=2,8,64}" "${REPS:=10}"
: "${TURNS:=direct:2 base:2 root:2 root:2 base:2 direct:2}" "${PERF:=1}" "${PERFDATA:=$HOME/perfdata}" "${END:=$(( $(date +%s) + 70 * 60 ))}"
export O WORK TRACE TABLES NS CONTAINER=pgtoast64
mkdir -p "$O"
step() { echo "$(date -u +%H:%M:%SZ) $*"; }
up() { L="$O/up-$1-$2-${TAG:-}.out"; bash toastfix/toast64_up.sh $1 $2 > "$L" 2>&1 && step "$1 $2: $(tail -1 "$L")" || { step "$1 $2 FAILED: $(tail -2 "$L" | tr '\n' ' ')"; step "BATCH STOPPED"; exit 1; }; }
{ uname -a; lscpu; numactl -H; head -3 /proc/meminfo; df -h /; T=$(curl -s -m 3 -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60') && curl -s -m 3 -H "X-aws-ec2-metadata-token: $T" http://169.254.169.254/latest/meta-data/instance-type; } > "$O/host.txt" 2>&1
export PMU=
if [ $PERF = 1 ]; then
  sysctl -w kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0 > /dev/null; tar xzf toastfix/thin/pg.tgz -C /
  command -v perf > /dev/null || DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y linux-tools-aws linux-tools-common > "$O/perf-install.txt" 2>&1
  step "$(perf --version 2>&1)"; PMU=cycles,instructions,l2d_cache_refill,stall_backend_mem,l1d_cache_refill
fi
up image x
up load plain; up load both; df -h / | tail -1 >> "$O/host.txt"
i=0; declare d_base=0 d_root=0 d_direct=0
for t in $TURNS; do
  i=$((i + 1)); b=${t%:*}; n=${t#*:}; export TAG=t$i; v=d_$b; first=${!v}; pl=plain; [ $b = direct ] && pl=direct
  up start $b
  UNTIL=$END python3 toastfix/toast64.py $pl "$O/$TAG-$b.json" $n $first $REPS > "$O/$TAG-$b.out" 2>&1 || step "RUN FAILED $TAG"
  eval "$v=$((first + n))"
  step "$TAG $b: $(grep -c ' ok ' "$O/$TAG-$b.out") ok, $(grep -c FAILED "$O/$TAG-$b.out") failed; $(tail -1 "$O/$TAG-$b.out")"
  if [ $PERF = 1 ] && [ $first = 0 ]; then
    C="xhead-same64"; [ $b = direct ] && C="xhead-same64 dhead-own64 dhead-same64 dhead-runs64"
    mkdir -p "$PERFDATA"
    for c in $C; do
      PMU= ONLY=$c perf record -a -g -F 299 -e cycles -o "$PERFDATA/$b-$c.data" -- python3 toastfix/toast64.py $pl "$O/perf-$b-$c.json" 1 0 6 > "$O/perf-$b-$c.out" 2>&1
      perf report -f -i "$PERFDATA/$b-$c.data" --comm postgres --no-children -g none --sort symbol --stdio 2>/dev/null | grep -v '^#' | grep . | head -60 > "$O/perf-$b-$c.sym.txt"
      perf report -f -i "$PERFDATA/$b-$c.data" --comm postgres --no-children -g caller,0.5,callee,function,percent --max-stack 12 --sort symbol --stdio 2>/dev/null | grep -v '^#' | head -400 > "$O/perf-$b-$c.callers.txt"
      step "perf $b $c: $(wc -l < "$O/perf-$b-$c.sym.txt") functions, $(grep -c ' ok ' "$O/perf-$b-$c.out") ok"
    done
  fi
done
uptime >> "$O/host.txt"; bash toastfix/toast64_up.sh down
step "ALL DONE"
