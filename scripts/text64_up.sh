#!/bin/bash
# The server for the long-text half of the text run: TABLES copies of one table in two forms, both frozen,
#   p01, p02, ...  body text STORAGE PLAIN     the 3,900 bytes are in the row, 2 rows per page
#   x01, x02, ...  body text STORAGE EXTERNAL  the row has a pointer; 2 chunks in the TOAST table, found by its index
# The rows are the same.  Not compressed in either form.  Settings as scripts/order64_up.sh.
# usage: text64_up.sh load | start | check | down
set -eu
cd "$(dirname "$0")/.."
C=${CONTAINER:-pgtext64}; VOL=${C}data; IMG=pgorder64
: "${LROWS:=131072}" "${TABLES:=64}" "${PAR:=32}" "${SB:=72GB}" "${LOADSB:=8GB}" "${O:=results/ec2g}" "${STOP_T:=300}" "${MARGIN:=64}"
: "${WORK:=$HOME/pgwork}" "${TRACE:=/dev/shm/scantrace}"
COLS="unique1 int4, unique2 int4, two int4, four int4, ten int4, twenty int4, hundred int4, thousand int4, twothousand int4, fivethous int4, tenthous int4, odd int4, even int4, stringu1 text, stringu2 text, string4 text"
OPT="-c max_connections=150 -c jit=off -c autovacuum=off -c wal_level=minimal -c max_wal_senders=0 -c max_wal_size=32GB -c checkpoint_timeout=1h -c log_min_duration_statement=0 -c io_method=worker -c io_min_workers=3 -c io_max_workers=3 -c logging_collector=on -c log_directory=/work/log -c log_filename=pg.log -c log_file_mode=0644 -c log_rotation_age=0 -c log_rotation_size=0"
mkdir -p "$O"
step() { echo "$(date '+%H:%M:%S') $*"; }
q() { docker exec -u postgres $C psql -X -v ON_ERROR_STOP=1 -d "${DB:-bench}" -At -c "$1"; }
up() { for i in $(seq 1 120); do docker exec -u postgres $C psql -X -d postgres -c 'select 1' >/dev/null 2>&1 && return 0; sleep 1; done; echo "server did not start"; docker logs --tail 5 $C; tail -5 "$WORK/log/pg.log"; return 1; }
new() { docker run -d --name $C --shm-size=2g -v $VOL:/var/lib/postgresql -v "$WORK:/work" -v "$TRACE:/tmp/scantrace" -e POSTGRES_HOST_AUTH_METHOD=trust $IMG postgres $OPT "$@" >/dev/null; }
kernel() { docker run --rm --privileged alpine:3.22 sh -c "$1"; }
HP=/sys/kernel/mm/hugepages/hugepages-2048kB/nr_hugepages
names() { for f in p x; do for k in $(seq 1 $TABLES); do printf "$f%02d " $k; done; done; }
st() { [ $1 = p ] && echo plain || echo external; }
# the relations of a table that a query on body reads: the table, and for x its TOAST table and that one's index
RELS="with r as (select c.relname as t, 'table' as what, c.oid from pg_class c where c.relname ~ '^[px][0-9][0-9]\$' union all select c.relname, 'toast', c.reltoastrelid from pg_class c where c.relname ~ '^x[0-9][0-9]\$' union all select c.relname, 'toast index', i.indexrelid from pg_class c join pg_index i on i.indrelid = c.reltoastrelid where c.relname ~ '^x[0-9][0-9]\$')"

case $1 in
load)
  docker rm -f $C >/dev/null 2>&1 || true; docker volume rm -f $VOL >/dev/null 2>&1 || true
  mkdir -p "$WORK/log" "$WORK/sql" "$WORK/out" "$TRACE"; chmod 1777 "$WORK" "$WORK/log" "$WORK/sql" "$WORK/out" "$TRACE"
  cp scripts/run64.sh "$WORK/run.sh"
  kernel "echo 0 > $HP" || true
  step "start for the load"; new -c shared_buffers=$LOADSB; sleep 3; up; sleep 2; up
  docker exec -u postgres $C createdb bench
  q "create extension pg_prewarm"; q "create extension pg_buffercache"
  step "generate $LROWS rows"; python3 scripts/gen_wisc.py $LROWS "$WORK/wisc.txt"
  python3 scripts/gen_body.py "$WORK/wisc.txt" "$WORK/body.txt"; chmod 644 "$WORK/body.txt"
  step "load, $PAR at a time"
  pids=""; n=0
  for t in $(names); do
    q "begin; create table $t ($COLS, body text storage $(st ${t%??})); copy $t from '/work/body.txt' with (freeze); commit" >/dev/null & pids="$pids $!"; n=$((n + 1))
    [ $((n % PAR)) = 0 ] && { for p in $pids; do wait $p || { echo "COPY FAILED"; exit 1; }; done; pids=""; }
  done
  for p in $pids; do wait $p || { echo "COPY FAILED"; exit 1; }; done
  rm -f "$WORK/wisc.txt" "$WORK/body.txt"
  step "vacuum analyze"
  for t in $(names); do echo "vacuum (analyze) $t;"; done | docker exec -i -u postgres $C psql -X -q -v ON_ERROR_STOP=1 -d bench
  q "checkpoint"
  q "$RELS select left(t, 1), what, count(*), min(c.relpages), max(c.relpages), min(c.reltuples)::bigint, max(c.reltuples)::bigint, min(c.relallvisible) from r join pg_class c on c.oid = r.oid group by 1, 2 order by 1, 2" | tee "$O/tables-long.txt"
  q "create extension pageinspect" >/dev/null 2>&1 && q "select 'levels below the root of the TOAST index', level from bt_metap((select 'pg_toast.' || relname from pg_class where oid = (select indexrelid from pg_index where indrelid = (select reltoastrelid from pg_class where relname = 'x01'))))" | tee -a "$O/tables-long.txt" || true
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
  step "prewarm, one relation after another"
  q "$RELS select format('select pg_prewarm(%L::regclass);', oid::regclass) from r order by t, what" | docker exec -i -u postgres $C psql -X -q -At -v ON_ERROR_STOP=1 -d bench > "$O/prewarm-long.txt"
  kernel "echo 1 > /proc/sys/vm/drop_caches" || true
  { date; q "select version()"
    q "select name || ' = ' || setting || coalesce(' ' || unit, '') from pg_settings where name in ('shared_buffers','huge_pages','huge_pages_status','huge_page_size','io_method','io_min_workers','io_max_workers','autovacuum','jit','synchronize_seqscans','max_connections','scan_order_mode','default_toast_compression','server_encoding','lc_collate') order by 1"
    q "select datcollate, pg_encoding_to_char(encoding) from pg_database where datname = 'bench'"
    docker exec $C sh -c 'sha256sum /pg/bin/postgres; nproc; free -m | head -2; grep -i hugepages_ /proc/meminfo; uname -r'; uptime; } > "$O/server-long.txt" 2>&1
  M=$(q "$RELS select sum(pg_relation_size(oid) / 8192) from r")
  G=$(q "$RELS select count(*) from pg_buffercache b join r on b.relfilenode = pg_relation_filenode(r.oid) where b.relforknumber = 0")
  step "pages of the relations: $M, in shared_buffers: $G"; [ "$M" = "$G" ] ;;
check)
  # every order returns every row of p and x once, with the same text in both
  i=0
  for k in "p02 0 0 32 1" "p02 2 77 1024 32" "x02 0 0 32 1" "x02 2 77 32 1" "x02 1 ${XFAR:-2048} ${XFAR:-2048} 1" "x02 1 32 ${XFAR:-2048} 1"; do
    set -- $k; i=$((i + 1))
    { printf '%s mode %s key %-3s group %-4s run %-2s ' $1 $2 $3 $4 $5
      q "set max_parallel_workers_per_gather = 0; set synchronize_seqscans = off; set scan_order_mode = $2; set scan_order_key = $3; set scan_order_group = $4; set scan_order_run = $5; select count(*), count(distinct ctid), sum(hashtextextended(t::text, 0)::numeric), count(*) filter (where body like '%needle%'), min(octet_length(body)), max(octet_length(body)) from $1 t" | tail -1; } > "$O/checkl-$i.txt" 2>&1 &
  done; wait
  cat "$O"/checkl-[0-9].txt | tee "$O/same-rows-long.txt"; rm -f "$O"/checkl-[0-9].txt
  N=$(grep -c -E " $LROWS[|]$LROWS[|]-?[0-9]+[|]" "$O/same-rows-long.txt" || true); D=$(awk -F'|' '{print $3, $4}' "$O/same-rows-long.txt" | sort -u | wc -l | tr -d ' ')
  step "orders that return all $LROWS rows once: $N of 6, different checksums: $D"; [ "$N" = 6 ] && [ "$D" = 1 ] ;;
down)
  docker stop -t $STOP_T $C >/dev/null; echo "2 MB pages reserved now: $(kernel "echo 0 > $HP; cat $HP")" ;;
*) echo "usage: text64_up.sh load|start|check|down"; exit 2 ;;
esac
