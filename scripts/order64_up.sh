#!/bin/bash
# The server for the many-core block-order run: TABLES copies of one Wisconsin-style table of ROWS rows (t01, t02, ...),
# frozen and all-visible from the load on (COPY FREEZE), each in its own run of consecutive shared buffers on 2 MB pages.
# usage: order64_up.sh image    the official image plus /pg (order/thin/pg.tgz: the build of order/Dockerfile)
#        order64_up.sh load     new data volume, load every table
#        order64_up.sh start    reserve 2 MB pages, start, prewarm the tables one after another, write the record
#        order64_up.sh check    does every block order return every row exactly once?
#        order64_up.sh down     stop, give the 2 MB pages back
set -eu
cd "$(dirname "$0")/.."
C=${CONTAINER:-pgorder64}; VOL=${C}data; IMG=pgorder64
: "${ROWS:=10000000}" "${TABLES:=64}" "${PAR:=32}" "${SB:=68GB}" "${LOADSB:=8GB}" "${O:=results/ec2f}" "${STOP_T:=300}" "${MARGIN:=64}"
: "${WORK:=$HOME/pgwork}" "${TRACE:=/dev/shm/scantrace}"
GEN=scripts/gen_wisc.py
COLS="unique1 int4, unique2 int4, two int4, four int4, ten int4, twenty int4, hundred int4, thousand int4, twothousand int4, fivethous int4, tenthous int4, odd int4, even int4, stringu1 text, stringu2 text, string4 text"
OPT="-c max_connections=150 -c jit=off -c autovacuum=off -c wal_level=minimal -c max_wal_senders=0 -c max_wal_size=32GB -c checkpoint_timeout=1h -c log_min_duration_statement=0 -c io_method=worker -c io_min_workers=3 -c io_max_workers=3 -c logging_collector=on -c log_directory=/work/log -c log_filename=pg.log -c log_file_mode=0644 -c log_rotation_age=0 -c log_rotation_size=0"
mkdir -p "$O"
step() { echo "$(date '+%H:%M:%S') $*"; }
q() { docker exec -u postgres $C psql -X -v ON_ERROR_STOP=1 -d "${DB:-bench}" -At -c "$1"; }
up() { for i in $(seq 1 120); do docker exec -u postgres $C psql -X -d postgres -c 'select 1' >/dev/null 2>&1 && return 0; sleep 1; done; echo "server did not start"; docker logs --tail 5 $C; tail -5 "$WORK/log/pg.log"; return 1; }
new() { docker run -d --name $C --shm-size=2g -v $VOL:/var/lib/postgresql -v "$WORK:/work" -v "$TRACE:/tmp/scantrace" -e POSTGRES_HOST_AUTH_METHOD=trust $IMG postgres $OPT "$@" >/dev/null; }
kernel() { docker run --rm --privileged alpine:3.22 sh -c "$1"; }
HP=/sys/kernel/mm/hugepages/hugepages-2048kB/nr_hugepages
names() { for k in $(seq 1 $TABLES); do printf 't%02d ' $k; done; }

case $1 in
image)
  docker pull -q postgres:19.0; docker pull -q alpine:3.22
  docker build -q -t $IMG order/thin
  { docker image inspect postgres:19.0 --format '{{.Id}} {{.RepoDigests}} {{.Architecture}}'; docker run --rm --entrypoint bash $IMG -c 'sha256sum /pg/bin/postgres; postgres --version'; } | tee "$O/image.txt" ;;
load)
  docker rm -f $C >/dev/null 2>&1 || true; docker volume rm -f $VOL >/dev/null 2>&1 || true
  mkdir -p "$WORK/log" "$WORK/sql" "$WORK/out" "$TRACE"; chmod 1777 "$WORK" "$WORK/log" "$WORK/sql" "$WORK/out" "$TRACE"
  cp scripts/run64.sh "$WORK/run.sh"
  kernel "echo 0 > $HP" || true
  step "start for the load"; new -c shared_buffers=$LOADSB; sleep 3; up; sleep 2; up
  docker exec -u postgres $C createdb bench
  q "create extension pg_prewarm"; q "create extension pg_buffercache"
  step "generate $ROWS rows"; python3 $GEN $ROWS "$WORK/wisc.txt"; chmod 644 "$WORK/wisc.txt"
  step "t01"; q "begin; create table t01 ($COLS); copy t01 from '/work/wisc.txt' with (freeze); commit"
  rm -f "$WORK/wisc.txt"
  q "copy t01 to '/work/t.bin' with (format binary)"
  step "the other $((TABLES - 1)) tables, $PAR at a time"
  k=2
  while [ $k -le $TABLES ]; do
    pids=""
    for j in $(seq 1 $PAR); do
      [ $k -le $TABLES ] || break
      t=$(printf 't%02d' $k)
      q "begin; create table $t (like t01); copy $t from '/work/t.bin' with (format binary, freeze); commit" >/dev/null & pids="$pids $!"
      k=$((k + 1))
    done
    for p in $pids; do wait $p || { echo "COPY FAILED"; exit 1; }; done
  done
  docker exec -u postgres $C rm -f /work/t.bin
  step "vacuum analyze"
  for t in $(names); do echo "vacuum (analyze) $t;"; done | docker exec -i -u postgres $C psql -X -q -v ON_ERROR_STOP=1 -d bench
  q "checkpoint"
  q "select count(*), min(relpages), max(relpages), min(relallvisible), max(relallvisible), min(reltuples)::bigint, max(reltuples)::bigint from pg_class where relname ~ '^t[0-9][0-9]\$'" | tee "$O/tables.txt"
  docker stop -t $STOP_T $C >/dev/null; step "LOAD DONE" ;;
start)
  docker stop -t $STOP_T $C >/dev/null 2>&1 || true; docker rm -f $C >/dev/null 2>&1 || true
  SRV="-c shared_buffers=$SB -c huge_pages=on -c huge_page_size=2MB"
  NEED=$(docker run --rm -u postgres -v $VOL:/var/lib/postgresql --entrypoint bash $IMG -c "postgres -D \$PGDATA $OPT $SRV -c logging_collector=off -C shared_memory_size_in_huge_pages 2>/dev/null" | tail -1)
  WANT=$((NEED + MARGIN)); GOT=0
  for i in 1 2 3; do
    GOT=$(kernel "sync; echo 3 > /proc/sys/vm/drop_caches; echo 1 > /proc/sys/vm/compact_memory; echo $WANT > $HP; cat $HP"); [ "$GOT" = "$WANT" ] && break; sleep 3
  done
  step "2 MB pages: needed $NEED, reserved $GOT"; [ "$GOT" = "$WANT" ] || exit 1
  new $SRV; up; sleep 1
  step "prewarm, one table after another"
  for t in $(names); do echo "select pg_prewarm('$t');"; done | docker exec -i -u postgres $C psql -X -q -At -v ON_ERROR_STOP=1 -d bench > "$O/prewarm.txt"
  kernel "echo 1 > /proc/sys/vm/drop_caches" || true
  { date; q "select version()"
    q "select name || ' = ' || setting || coalesce(' ' || unit, '') from pg_settings where name in ('shared_buffers','huge_pages','huge_pages_status','huge_page_size','io_method','io_min_workers','io_max_workers','autovacuum','jit','synchronize_seqscans','max_connections','scan_order_mode','scan_order_group','scan_order_key','scan_order_run','scan_trace_every') order by 1"
    echo "table | pages in shared_buffers | span of buffer numbers | correlation of buffer number and block number"
    q "select c.relname, count(*), max(b.bufferid) - min(b.bufferid) + 1, round(corr(b.bufferid, b.relblocknumber)::numeric, 6) from pg_buffercache b join pg_class c on b.relfilenode = pg_relation_filenode(c.oid) where c.relname ~ '^t[0-9][0-9]\$' and b.relforknumber = 0 group by 1 order by 1"
    docker exec $C sh -c 'sha256sum /pg/bin/postgres; nproc; free -m | head -2; grep -i hugepages_ /proc/meminfo; uname -r'; uptime; } > "$O/server.txt" 2>&1
  M=$(q "select sum(pg_relation_size(oid) / 8192) from pg_class where relname ~ '^t[0-9][0-9]\$'")
  G=$(q "select count(*) from pg_buffercache b join pg_class c on b.relfilenode = pg_relation_filenode(c.oid) where c.relname ~ '^t[0-9][0-9]\$' and b.relforknumber = 0")
  B=$(awk -F'|' '/^t[0-9][0-9][|]/ && ($2 != $3 || $4 != "1.000000")' "$O/server.txt" | wc -l | tr -d ' ')
  step "pages of the tables: $M, in shared_buffers: $G, tables not in consecutive buffers: $B"; [ "$M" = "$G" ] ;;
check)
  # mode key group run synchronize_seqscans: rows, distinct ctids, a checksum over all columns
  i=0
  for k in "0 0 32 1 off" "1 512 1024 1 off" "1 16 1024 1 off" "2 1 1024 32 off" "2 77 1024 32 on" "2 5 32 1 on"; do
    set -- $k; i=$((i + 1))
    { printf 'mode %s key %-3s group %-4s run %-2s synchronize_seqscans %-3s ' $1 $2 $3 $4 $5
      q "set max_parallel_workers_per_gather = 0; set synchronize_seqscans = $5; set work_mem = '700MB'; set scan_order_mode = $1; set scan_order_key = $2; set scan_order_group = $3; set scan_order_run = $4; select count(*), count(distinct ctid), sum(hashtextextended(t::text, 0)::numeric) from t02 t" | tail -1; } > "$O/check-$i.txt" 2>&1 &
  done; wait
  cat "$O"/check-[0-9].txt | tee "$O/same-rows.txt"; rm -f "$O"/check-[0-9].txt
  N=$(grep -c -E " $ROWS[|]$ROWS[|]-?[0-9]+\$" "$O/same-rows.txt" || true); D=$(awk -F'|' '{print $3}' "$O/same-rows.txt" | sort -u | wc -l | tr -d ' ')
  step "block orders that return all $ROWS rows once: $N of 6, different checksums: $D"; [ "$N" = 6 ] && [ "$D" = 1 ] ;;
down)
  docker stop -t $STOP_T $C >/dev/null; echo "2 MB pages reserved now: $(kernel "echo 0 > $HP; cat $HP")" ;;
*) echo "usage: order64_up.sh image|load|start|check|down"; exit 2 ;;
esac
