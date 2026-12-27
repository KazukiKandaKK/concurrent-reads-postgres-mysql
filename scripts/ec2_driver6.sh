#!/bin/bash
# 64 cores (c8g.16xlarge), fifth instance batch: N serial scans of one table side by side, block order changed per session.
# Does the loss of scans that walk together (results/ec2e: 11%) go away, and is walking together faster
# than N separate tables when 64 scans share the L3 cache?  Conditions: scripts/orderscan64.py.
#   main1, main2   every N, every block order, count(*) and sum(unique1); main2 stops before LIMIT_MIN minutes
#   late           the second of two scans starts late (one table / two tables both ways round); random arrivals with
#                  synchronize_seqscans on and off
#   fine           the time of every page for N = 2 and the largest N
# On the instance it runs as root (the server's files are not readable for others):  sudo bash scripts/ec2_driver6.sh
# Also runs on a small machine with small values as a rehearsal (no perf).  A failing step is logged and the batch goes on.
# The last line is "ALL DONE".
set -u
cd "$(dirname "$0")/.."
: "${PHASES:=machine perfsetup image load start check main1 late fine main2 late2}"
: "${O:=results/ec2f}" "${WORK:=$HOME/pgwork}" "${TRACE:=/dev/shm/scantrace}" "${TABLES:=64}" "${NS:=2,4,8,16,32,64}"
: "${PASSES1:=3}" "${PASSES2:=6}" "${LPASSES:=2}" "${REPS:=10}" "${LREPS:=12}" "${LIMIT_MIN:=55}"
export O WORK TRACE TABLES NS
export CONTAINER=pgorder64
END=$(( $(date +%s) + LIMIT_MIN * 60 ))
mkdir -p "$O"
step() { echo "$(date -u +%H:%M:%SZ) $*"; }
has() { case " $PHASES " in *" $1 "*) return 0 ;; esac; return 1; }
up() { OK=1; bash scripts/order64_up.sh $1 > "$O/up-$1.out" 2>&1 || OK=0; [ $OK = 1 ] && step "$1: $(tail -1 "$O/up-$1.out")" || step "$1 FAILED: $(tail -2 "$O/up-$1.out" | tr '\n' ' ')"; }
scan() {  # <name> <plan> <passes> <first> <reps>
  python3 scripts/orderscan64.py $2 "$O/$1.json" $3 $4 $5 > "$O/$1.out" 2>&1 || step "RUN FAILED $1: $(tail -1 "$O/$1.out")"
  step "$1: $(grep -c ' ok ' "$O/$1.out") ok, $(grep -c FAILED "$O/$1.out") failed; $(tail -1 "$O/$1.out")"
}

if has machine; then
  { uname -a; lscpu 2>/dev/null; numactl -H 2>/dev/null; head -3 /proc/meminfo 2>/dev/null; python3 --version; docker version --format 'docker {{.Server.Version}}'; df -h /
    echo "THP: $(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null)"
    curl -s -m 3 -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' > /tmp/tok 2>/dev/null \
      && for k in instance-type placement/availability-zone ami-id; do echo "$k: $(curl -s -m 3 -H "X-aws-ec2-metadata-token: $(cat /tmp/tok)" http://169.254.169.254/latest/meta-data/$k)"; done
  } > "$O/host.txt" 2>&1
  step "machine: $(grep -E '^CPU\(s\)' "$O/host.txt" | tr -s ' ') $(grep instance-type "$O/host.txt")"
fi

if has perfsetup; then
  # the events of the cores that this machine lets us count, tried one at a time; at most 7, more would take turns
  sudo sysctl -w kernel.perf_event_paranoid=-1 > "$O/perfsetup.txt" 2>&1
  EV=""
  for e in cycles instructions ll_cache_miss_rd ll_cache_rd l2d_cache_refill stall_backend_mem l3d_cache_refill bus_access l1d_cache_refill; do
    sudo perf stat -a -x , -e $e -o /tmp/pe -- sleep 0.2 2>> "$O/perfsetup.txt"; cat /tmp/pe >> "$O/perfsetup.txt" 2>/dev/null
    grep -qE '^[1-9][0-9]*,' /tmp/pe 2>/dev/null && [ "$(echo $EV | tr ',' '\n' | grep -c .)" -lt 7 ] && EV="$EV${EV:+,}$e"
  done
  echo "$EV" > "$O/pmu-events.txt"; step "perf events: ${EV:-none}"
fi
PMU=$(cat "$O/pmu-events.txt" 2>/dev/null || true); export PMU

for p in image load start check; do has $p || continue; up $p; [ $OK = 1 ] || { step "BATCH STOPPED"; exit 1; }; done
has main1 && scan main1 main $PASSES1 0 $REPS
has late && scan late late $LPASSES 0 $LREPS
has fine && scan fine fine 1 0 4
has main2 && UNTIL=$END scan main2 main $PASSES2 $PASSES1 $REPS
has late2 && [ $(date +%s) -lt $((END - 150)) ] && scan late2 late 1 $LPASSES $LREPS
uptime >> "$O/host.txt"
step "ALL DONE"
