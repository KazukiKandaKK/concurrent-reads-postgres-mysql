#!/bin/bash
# 64 cores, MySQL (IMG, default 8.4.13): do sessions on one table hold each other up?  (myscan.py, mysql_up.sh)
# Runs as root there; on a small machine with small values as a rehearsal.  Last line "ALL DONE".
set -u
cd "$(dirname "$0")/.."
: "${O:=results/ec2l}" "${WORK:=$HOME/mywork}" "${TABLES:=64}" "${NS:=2,8,16,32,64}" "${REPS:=8}" "${PERFDATA:=$HOME/perfdata}"
: "${P1:=5}" "${P2:=3}" "${P3:=3}" "${M1:=32}" "${M2:=9}" "${M3:=7}" "${PERF:=1}"
export O WORK TABLES NS CONTAINER=myscan IMG=${IMG:-mysql:8.4.13}
mkdir -p "$O"
step() { echo "$(date -u +%H:%M:%SZ) $*"; }
up() { L="$O/up-$1.out"; bash mysql/mysql_up.sh $1 > "$L" 2>&1 && step "$1: $(tail -1 "$L")" || { step "$1 FAILED: $(tail -2 "$L" | tr '\n' ' ')"; step "BATCH STOPPED"; exit 1; }; }
scan() {  # <plan> <passes> <minutes>
  UNTIL=$(( $(date +%s) + $3 * 60 )) python3 mysql/myscan.py $1 "$O/$1.json" $2 0 $REPS > "$O/$1.out" 2>&1 || step "RUN FAILED $1"
  step "$1: $(grep -c ' ok ' "$O/$1.out") ok, $(grep -c FAILED "$O/$1.out") failed; $(tail -1 "$O/$1.out")"
}
{ uname -a; lscpu; numactl -H; head -3 /proc/meminfo; df -h /; T=$(curl -s -m 3 -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60') && curl -s -m 3 -H "X-aws-ec2-metadata-token: $T" http://169.254.169.254/latest/meta-data/instance-type; } > "$O/host.txt" 2>&1
export PMU=
if [ $PERF = 1 ]; then
  sysctl -w kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0 > /dev/null
  command -v perf > /dev/null || DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y linux-tools-aws linux-tools-common > "$O/perf-install.txt" 2>&1
  step "$(perf --version 2>&1)"; PMU=cycles,instructions,l2d_cache_refill,stall_backend_mem
fi
up load; up check
scan main $P1 $M1
if [ $PERF = 1 ]; then
  # function names: the image's mysqld is stripped, its .gnu_debugdata section holds the symbol table
  mkdir -p "$PERFDATA"; docker cp -q myscan:/usr/sbin/mysqld /usr/sbin/mysqld
  objcopy --dump-section .gnu_debugdata=/tmp/dd.xz /usr/sbin/mysqld /tmp/mysqld.copy && xz -dc /tmp/dd.xz > /tmp/dd.elf
  ID=$(readelf -n /usr/sbin/mysqld | awk '/Build ID/ {print $3}'); mkdir -p /usr/lib/debug/.build-id/${ID:0:2}; cp /tmp/dd.elf /usr/lib/debug/.build-id/${ID:0:2}/${ID:2}.debug
  for c in look-one look-own64 look-same64 look-far64 off-own64 off-same64; do
    PMU= ONLY=$c perf record -a -g -F 299 -e cycles -o "$PERFDATA/$c.data" -- python3 mysql/myscan.py main "$O/perf-$c.json" 1 0 6 > "$O/perf-$c.out" 2>&1
    perf report -f -i "$PERFDATA/$c.data" --comm connection --no-children -g none --sort symbol --stdio 2>"$O/perf-$c.err" | grep -v '^#' | grep . | head -60 > "$O/perf-$c.sym.txt"
    perf report -f -i "$PERFDATA/$c.data" --no-children -g none --sort comm,dso --stdio 2>/dev/null | grep -v '^#' | grep . | head -20 > "$O/perf-$c.comm.txt"
    perf report -f -i "$PERFDATA/$c.data" --comm connection --no-children -g caller,0.5,callee,function,percent --max-stack 12 --sort symbol --stdio 2>/dev/null | grep -v '^#' | head -400 > "$O/perf-$c.callers.txt"
    step "perf $c: $(wc -l < "$O/perf-$c.sym.txt") functions, $(grep -c ' ok ' "$O/perf-$c.out") ok"
  done
fi
[ $P2 = 0 ] || scan ahi $P2 $M2
[ $P3 = 0 ] || scan nops $P3 $M3
up drop
df -h / | tail -1 >> "$O/host.txt"; uptime >> "$O/host.txt"
step "ALL DONE"
