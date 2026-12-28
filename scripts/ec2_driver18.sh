#!/bin/bash
# 64 cores.  Part 1: PostgreSQL 19.0 with the rows and questions of the MySQL runs (pgsame/).
#            Part 2: MySQL 9.7.4 whose sessions can search the primary key index in copies of its upper pages (mysql/upper/).
# Runs as root there; on a small machine with small values as a rehearsal.  Last line "ALL DONE".
set -u
cd "$(dirname "$0")/.."
: "${O:=results/ec2t}" "${TABLES:=64}" "${NS:=2,8,16,32,64}" "${REPS:=8}" "${P1:=5}" "${M1:=32}" "${P2:=5}" "${M2:=34}" "${PERF:=1}" "${PERFDATA:=$HOME/perfdata}"
: "${PARTS:=12}" "${POOL:=16G}" "${MYHPAGES:=9000}"
export O TABLES NS
mkdir -p "$O"
step() { echo "$(date -u +%H:%M:%SZ) $*"; }
do_() { L="$O/$1.out"; shift; "$@" > "$L" 2>&1 && step "$(basename "$L" .out): $(tail -1 "$L")" || { step "$(basename "$L" .out) FAILED: $(tail -2 "$L" | tr '\n' ' ')"; step "BATCH STOPPED"; exit 1; }; }
{ uname -a; lscpu; head -3 /proc/meminfo; df -h /; } > "$O/host.txt" 2>&1
if [ $PERF = 1 ]; then
  sysctl -w kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0 > /dev/null
  command -v perf > /dev/null || DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y linux-tools-aws linux-tools-common > "$O/perf-install.txt" 2>&1
  step "$(perf --version 2>&1)"; mkdir -p "$PERFDATA"
fi

case $PARTS in *1*)
  export WORK=${PGWORK:-$HOME/pgsamework} CONTAINER=pgsame
  do_ pg-load bash pgsame/pgsame_up.sh load
  do_ pg-check bash pgsame/pgsame_up.sh check; grep "tables with" "$O/pg-check.out" | sed 's/^/  /'
  UNTIL=$(( $(date +%s) + M1 * 60 )) python3 pgsame/pgscan.py main "$O/pg.json" $P1 0 $REPS > "$O/pg.out" 2>&1 || step "RUN FAILED pg"
  step "pg: $(grep -c ' ok ' "$O/pg.out") ok, $(grep -c FAILED "$O/pg.out") failed; $(tail -1 "$O/pg.out")"
  python3 mysql/table_same.py "$O/pg.json" > "$O/table-pg.txt"
  do_ pg-drop bash pgsame/pgsame_up.sh drop ;;
esac

case $PARTS in *2*)
  export WORK=${MYWORK:-$HOME/myupperwork} CONTAINER=myupper IMG=my-upper FORMS=s POOL HPAGES=$MYHPAGES
  do_ my-image docker build -q -t my-upper mysql/upper/thin
  docker run --rm --entrypoint sh my-upper -c 'sha256sum /my/bin/mysqld; mysqld --version' > "$O/my-binary.txt" 2>&1
  do_ my-load bash mysql/mysql_up.sh load
  do_ my-check python3 mysql/upper/myupper.py check
  UNTIL=$(( $(date +%s) + M2 * 60 )) python3 mysql/upper/myupper.py run "$O/upper.json" $P2 0 $REPS > "$O/upper.out" 2>&1 || step "RUN FAILED upper"
  step "upper: $(grep -c ' ok ' "$O/upper.out") ok, $(grep -c FAILED "$O/upper.out") failed; $(tail -1 "$O/upper.out")"
  python3 mysql/upper/table_upper.py "$O/upper.json" > "$O/table-upper.txt"
  if [ $PERF = 1 ]; then
    docker cp -q myupper:/my /my
    for u in 0 11; do
      MODES=$u FULL=99 perf record -a -g -F 299 -e cycles -o "$PERFDATA/u$u.data" -- python3 mysql/upper/myupper.py run "$O/perf-u$u.json" 1 0 6 > "$O/perf-u$u.out" 2>&1
      # the run of same<N> alone: the times are in the json (t), perf's clock is not the wall clock, so both runs are in here
      perf report -f -i "$PERFDATA/u$u.data" --comm connection --no-children -g none --sort symbol --stdio 2> /dev/null | grep -v '^#' | grep . | head -40 > "$O/perf-u$u.sym.txt"
      step "perf mode $u: $(wc -l < "$O/perf-u$u.sym.txt") functions"
    done
  fi
  do_ my-drop bash mysql/mysql_up.sh drop ;;
esac
df -h / | tail -1 >> "$O/host.txt"; uptime >> "$O/host.txt"
step "ALL DONE"
