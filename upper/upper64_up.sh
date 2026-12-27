#!/bin/bash
# The server for upper64.py: compress/compress64_up.sh with the build of upper/Dockerfile and two forms of the same
# 3,900 bytes of English (e external, l lz4).
# usage: upper64_up.sh image | load | start | down | drop
set -eu
cd "$(dirname "$0")/.."
H=upper; C=${CONTAINER:-pgupper64}; IMG=pgupper64; VOL=pgupper64
: "${TABLES:=64}" "${PAR:=32}" "${WPAR:=8}" "${O:=results/ec2j}" "${MARGIN:=64}" "${WORK:=$HOME/pgwork}" "${TRACE:=/dev/shm/scantrace}"
F=${FORMS:-e l}; L=3900; R=${LROWS:-131072}; SB=${SB:-68GB}
COLS="unique1 int4, unique2 int4, two int4, four int4, ten int4, twenty int4, hundred int4, thousand int4, twothousand int4, fivethous int4, tenthous int4, odd int4, even int4, stringu1 text, stringu2 text, string4 text"
OPT="-c max_connections=150 -c jit=off -c autovacuum=off -c wal_level=minimal -c max_wal_senders=0 -c max_wal_size=${WAL:-32GB} -c min_wal_size=128MB -c checkpoint_timeout=1h -c log_min_duration_statement=0 -c io_method=worker -c io_min_workers=3 -c io_max_workers=3 -c logging_collector=on -c log_directory=/work/log -c log_filename=pg.log -c log_file_mode=0644 -c log_rotation_age=0 -c log_rotation_size=0"
mkdir -p "$O"
step() { echo "$(date '+%H:%M:%S') $*"; }
q() { docker exec -u postgres $C psql -X -v ON_ERROR_STOP=1 -d bench -At -c "$1"; }
up() { for i in $(seq 1 120); do docker exec -u postgres $C psql -X -h localhost -d postgres -c 'select 1' >/dev/null 2>&1 && return 0; sleep 1; done; echo "server did not start"; docker logs --tail 5 $C; tail -5 "$WORK/log/pg.log"; return 1; }
new() { docker run -d --name $C --shm-size=2g -v $VOL:/var/lib/postgresql -v "$WORK:/work" -v "$TRACE:/tmp/scantrace" -e POSTGRES_HOST_AUTH_METHOD=trust $IMG postgres $OPT "$@" >/dev/null; }
kernel() { docker run --rm --privileged alpine:3.22 sh -c "$1"; }
gone() { docker stop -t 300 $C >/dev/null 2>&1 || true; docker rm -f $C >/dev/null 2>&1 || true; }
HP=/sys/kernel/mm/hugepages/hugepages-2048kB/nr_hugepages
how() { case $1 in e) echo "storage external" ;; g) echo "compression pglz" ;; l) echo "compression lz4" ;; esac; }
RELS="with t as (select oid, relname::text as t, reltoastrelid as o from pg_class where relname ~ '^[egl][0-9][0-9]\$'), r as (select t, 'table' as what, oid from t union all select t, 'toast', o from t union all select t, 'toast index', i.indexrelid from t join pg_index i on i.indrelid = t.o)"

case $1 in
image) docker build -q -t $IMG upper/thin >/dev/null; step "$(docker run --rm --entrypoint sh $IMG -c 'postgres --version; sha256sum /pg/bin/postgres | cut -c1-12; pg_config --configure | grep -o with-lz4' | tr '\n' ' ')" ;;
load)
  gone; docker volume rm -f $VOL >/dev/null 2>&1 || true
  mkdir -p "$WORK/log" "$WORK/sql" "$WORK/out" "$TRACE"; chmod 1777 "$WORK" "$WORK/log" "$WORK/sql" "$WORK/out" "$TRACE"
  cp scripts/run64.sh "$WORK/run.sh"; kernel "echo 0 > $HP" || true
  step "start for the load"; new -c shared_buffers=${LOADSB:-8GB}; sleep 3; up
  docker exec -u postgres $C createdb bench
  for e in pg_prewarm pg_buffercache pageinspect; do q "create extension $e" >/dev/null; done
  python3 scripts/gen_wisc.py $R "$WORK/wisc.txt"; python3 compress/gen_book.py rows compress/pool.txt "$WORK/wisc.txt" "$WORK/body.txt" $L; chmod 644 "$WORK/body.txt"
  step "load, $PAR at a time"; pids=""; n=0
  for f in $F; do for k in $(seq 1 $TABLES); do
    t=$(printf "$f%02d" $k)
    docker exec -u postgres $C psql -X -q -v ON_ERROR_STOP=1 -d bench -c "begin; create table $t ($COLS, body text $(how $f)); copy $t from '/work/body.txt' with (freeze); commit" -c "vacuum (analyze) $t" & pids="$pids $!"; n=$((n + 1))
    [ $((n % PAR)) = 0 ] && { for p in $pids; do wait $p || { echo "LOAD FAILED"; exit 1; }; done; pids=""; }
  done; done
  for p in $pids; do wait $p || { echo "LOAD FAILED"; exit 1; }; done
  rm -f "$WORK/wisc.txt" "$WORK/body.txt"; q checkpoint
  { q "$RELS select left(t, 1), what, count(*), min(pg_relation_size(oid) / 8192), max(pg_relation_size(oid) / 8192) from r group by 1, 2 order by 1, 2"
    for f in $F; do
      q "select '$f', 'stored bytes: average, min, max', round(avg(pg_column_size(body))), min(pg_column_size(body)), max(pg_column_size(body)), 'raw', min(octet_length(body)), max(octet_length(body)), 'rows', count(*), 'in TOAST', count(pg_column_toast_chunk_id(body)), 'method', string_agg(distinct coalesce(pg_column_compression(body), 'none'), ',') from ${f}01"
      q "select '$f', 'chunks per value', c, count(*) from (select count(*) as c from $(q "select reltoastrelid::regclass from pg_class where relname = '${f}01'") group by chunk_id) z group by 3 order by 3"
      q "select '$f', 'index pages per level', btpo_level, count(*) from (select (bt_page_stats(i, b::int)).btpo_level from (select i.indexrelid::regclass::text as i, generate_series(1, pg_relation_size(i.indexrelid) / 8192 - 1) as b from pg_index i where indrelid = (select reltoastrelid from pg_class where relname = '${f}01')) z) y group by 3 order by 3 desc"
    done; } | tee "$O/tables-$H.txt"
  gone; step "LOAD DONE" ;;
start)
  gone
  SRV="-c shared_buffers=$SB -c huge_pages=on -c huge_page_size=2MB"
  NEED=$(docker run --rm -u postgres -v $VOL:/var/lib/postgresql --entrypoint bash $IMG -c "postgres -D \$PGDATA $OPT $SRV -c logging_collector=off -C shared_memory_size_in_huge_pages 2>/dev/null" | tail -1)
  WANT=$((NEED + MARGIN)); GOT=0
  for i in 1 2 3; do
    GOT=$(kernel "sync; echo 3 > /proc/sys/vm/drop_caches; echo 1 > /proc/sys/vm/compact_memory; echo $WANT > $HP; cat $HP"); [ "$GOT" = "$WANT" ] && break; sleep 3
  done
  step "2 MB pages: needed $NEED, reserved $GOT"; [ "$GOT" = "$WANT" ] || exit 1
  new $SRV; up
  step "prewarm, $WPAR relations at a time"
  q "$RELS select oid from r order by t, what" > "$WORK/oids.txt"
  docker exec -u postgres $C sh -c "xargs -P $WPAR -I% psql -X -q -At -v ON_ERROR_STOP=1 -d bench -c 'select pg_prewarm(%::regclass)' < /work/oids.txt > /dev/null"
  kernel "echo 1 > /proc/sys/vm/drop_caches" || true
  { date; q "select version()"; docker exec $C sh -c "sha256sum /pg/bin/postgres; ldd /pg/bin/postgres | grep lz4; dpkg -s liblz4-1 | grep Version; free -m | head -2; grep -i hugepages_ /proc/meminfo; uname -r"
    q "select name || ' = ' || setting || coalesce(' ' || unit, '') from pg_settings where name in ('shared_buffers','huge_pages_status','io_method','autovacuum','jit','data_checksums','scan_order_mode','toast_index_private','default_toast_compression') order by 1"; } > "$O/server-$H.txt" 2>&1
  M=$(q "$RELS select sum(pg_relation_size(oid) / 8192) from r"); G=$(q "$RELS select count(*) from pg_buffercache b join r on b.relfilenode = pg_relation_filenode(r.oid) where b.relforknumber = 0")
  step "pages: $M, in shared_buffers: $G"; [ "$M" = "$G" ] || exit 1
  # every form and order returns the same rows and text; then the pages one query visits
  X="$O/check-$H.txt"; T=$(for f in $F; do printf "$f%02d $f%02d " 1 $TABLES; done); : > "$X"
  for t in $T; do for m in "0 0 32 0" "0 0 32 1" "0 0 32 2" "0 0 32 3" "1 1024 2048 3" "1 32 2048 7" "2 7 32 0" "2 7 32 3" "2 7 256 3"; do set -- $m
    echo "$t mode $1/$4 $(q "set toast_index_private = $4; set enable_presorted_aggregate = off; set scan_order_mode = $1; set scan_order_key = $2; set scan_order_group = $3; set scan_order_run = 1; select count(*), count(distinct ctid), sum(hashtextextended(t::text, 0)::numeric), count(*) filter (where body like '%needle%'), count(*) filter (where body like 'ab%') from $t t" | tail -1)" >> "$X" & done; done; wait
  for t in $T; do for v in 0 1 2 3 7; do echo "$t private $v visits $(q "set toast_index_private = $v; explain (analyze, buffers, costs off, timing off, summary off) select count(*) from $t where body like 'ab%'" | grep -m1 -o 'shared hit.*')"; done; done >> "$X"
  N=$(grep -c " $R[|]$R[|]" "$X" || true); D=$(grep mode "$X" | awk '{print $4}' | sort -u | wc -l | tr -d ' '); W=$(( $(echo $T | wc -w) * 9 ))
  step "$H: $N of $W checks return every row once, different contents: $D; $(grep "^e01 private" "$X" | tr '\n' ' ')"; [ "$N" = "$W" ] && [ "$D" = 1 ] ;;
down) gone; echo "2 MB pages reserved now: $(kernel "echo 0 > $HP; cat $HP")" ;;
drop) gone; kernel "echo 0 > $HP" || true; docker volume rm -f $VOL >/dev/null; step "dropped $VOL" ;;
*) echo "usage"; exit 2 ;;
esac
