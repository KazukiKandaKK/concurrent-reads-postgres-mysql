#!/bin/bash
# The server for pgscan.py: official postgres image, the rows of mysql/mysql_up.sh, everything in shared_buffers.
#   s  short rows, primary key id, index on k      p  plus 3,900 bytes, not compressed      z  the same, default compression
#   o  plus 16,000 bytes, not compressed           (the texts are moved to TOAST by PostgreSQL itself)
# usage: pgsame_up.sh load | check | drop
set -eu
cd "$(dirname "$0")/.."
C=${CONTAINER:-pgsame}; IMG=${PGIMG:-postgres:19.0}; VOL=${C}data
: "${TABLES:=64}" "${PAR:=16}" "${O:=results/ec2t}" "${WORK:=$HOME/pgsamework}" "${SB:=72GB}" "${HPAGES:=38500}"
: "${RS:=250000}" "${RP:=49152}" "${RO:=24576}"
FORMS="s p z o"
COLS="id int not null, k int not null, unique1 int, unique2 int, two int, four int, ten int, twenty int, hundred int, thousand int, twothousand int, fivethous int, tenthous int, odd int, even int, stringu1 varchar(8), stringu2 varchar(8), string4 varchar(8)"
mkdir -p "$O"
step() { echo "$(date '+%H:%M:%S') $*"; }
q() { docker exec -u postgres $C psql -X -v ON_ERROR_STOP=1 -d bench -At -c "$1"; }
kernel() { docker run --rm --privileged alpine:3.22 sh -c "$1"; }
HP=/sys/kernel/mm/hugepages/hugepages-2048kB/nr_hugepages
gone() { docker stop -t 300 $C >/dev/null 2>&1 || true; docker rm -f -v $C >/dev/null 2>&1 || true; docker volume rm -f $VOL >/dev/null 2>&1 || true; }
rows() { case $1 in s) echo $RS ;; p|z) echo $RP ;; o) echo $RO ;; esac; }
file() { case $1 in z) echo p ;; *) echo $1 ;; esac; }
RELS="with t as (select oid, relname::text as t, reltoastrelid as o from pg_class where relname ~ '^[spzo][0-9][0-9]\$'), r as (select t, 'table' as what, oid from t union all select t, 'index ' || c.relname, i.indexrelid from t join pg_index i on i.indrelid = t.oid join pg_class c on c.oid = i.indexrelid union all select t, 'toast', o from t where o <> 0 union all select t, 'toast index', i.indexrelid from t join pg_index i on i.indrelid = t.o)"

case $1 in
load)
  gone; mkdir -p "$WORK/sql" "$WORK/out"; chmod 1777 "$WORK" "$WORK/sql" "$WORK/out"; cp scripts/run64.sh "$WORK/run.sh"
  W=scripts/gen_wisc.py
  python3 $W $RS "$WORK/w" && python3 mysql/gen_rows.py "$WORK/w" "$WORK/s.txt" $RS
  python3 $W $RP "$WORK/w" && python3 compress/gen_book.py rows compress/pool.txt "$WORK/w" "$WORK/b" 3900 && python3 mysql/gen_rows.py "$WORK/b" "$WORK/p.txt" $RP
  python3 $W $RO "$WORK/w" && python3 compress/gen_book.py rows compress/pool.txt "$WORK/w" "$WORK/b" 16000 && python3 mysql/gen_rows.py "$WORK/b" "$WORK/o.txt" $RO
  rm -f "$WORK/w" "$WORK/b"; chmod 644 "$WORK"/*.txt; shasum -a 256 "$WORK"/*.txt 2>/dev/null | sed "s,$WORK/,," > "$O/data.sha256" || sha256sum "$WORK"/*.txt | sed "s,$WORK/,," > "$O/data.sha256"
  GOT=$(kernel "sync; echo 3 > /proc/sys/vm/drop_caches; echo 1 > /proc/sys/vm/compact_memory; echo $HPAGES > $HP; cat $HP"); step "2 MB pages: wanted $HPAGES, reserved $GOT"; [ "$GOT" = "$HPAGES" ] || exit 1
  docker run -d --name $C --shm-size=2g --security-opt seccomp=unconfined -v $VOL:/var/lib/postgresql -v "$WORK:/work" -e POSTGRES_HOST_AUTH_METHOD=trust -e POSTGRES_DB=bench $IMG postgres \
    -c shared_buffers=$SB -c huge_pages=on -c max_connections=150 -c jit=off -c autovacuum=off -c wal_level=minimal -c max_wal_senders=0 -c max_wal_size=${WAL:-32GB} -c checkpoint_timeout=1h >/dev/null
  for i in $(seq 1 120); do docker exec -u postgres $C psql -X -h localhost -d bench -c 'select 1' >/dev/null 2>&1 && break; sleep 1; done
  for e in pg_prewarm pg_buffercache pageinspect; do q "create extension $e" >/dev/null; done
  step "load, $PAR tables at a time"; pids=""; n=0
  for f in $FORMS; do for i in $(seq 1 $TABLES); do t=$(printf "$f%02d" $i)
    B=""; case $f in p|o) B=", body text storage external" ;; z) B=", body text" ;; esac
    X=""; [ $f = s ] && X="create index ${t}_k on $t (k);"
    docker exec -u postgres $C psql -X -q -v ON_ERROR_STOP=1 -d bench -c "begin; create table $t ($COLS$B); copy $t from '/work/$(file $f).txt' with (freeze); alter table $t add primary key (id); $X commit" -c "vacuum (analyze) $t" > "$WORK/out/load.$t" 2>&1 & pids="$pids $!"; n=$((n + 1))
    [ $((n % PAR)) = 0 ] && { for p in $pids; do wait $p || { echo "LOAD FAILED"; cat "$WORK"/out/load.*; exit 1; }; done; pids=""; }
  done; done
  for p in $pids; do wait $p || { echo "LOAD FAILED"; cat "$WORK"/out/load.*; exit 1; }; done
  rm -f "$WORK"/*.txt "$WORK"/out/load.*; q checkpoint >/dev/null
  q "$RELS select oid from r" > "$WORK/oids.txt"
  docker exec -u postgres $C sh -c "xargs -P 8 -I% psql -X -q -At -v ON_ERROR_STOP=1 -d bench -c 'select pg_prewarm(%::regclass)' < /work/oids.txt > /dev/null"
  M=$(q "$RELS select sum(pg_relation_size(oid) / 8192) from r"); G=$(q "$RELS select count(*) from pg_buffercache b join r on b.relfilenode = pg_relation_filenode(r.oid) where b.relforknumber = 0")
  step "LOAD DONE, pages $M, in shared_buffers $G"; [ "$M" = "$G" ] ;;
check)
  X="$O/check-pg.txt"; : > "$X"
  for f in $FORMS; do for i in $(seq 1 $TABLES); do t=$(printf "$f%02d" $i)
    B="0"; [ $f = s ] || B="sum(hashtext(body)::bigint), sum(length(body)), count(*) filter (where body like 'ab%'), count(*) filter (where body like '%needle%')"
    q "select '$t', '$f', count(*), sum(two), sum(k), sum(hashtext(concat_ws(',', id, k, unique1, stringu1, string4))::bigint), $B from $t" >> "$X" & [ $((i % PAR)) = 0 ] && wait
  done; wait; done
  for f in $FORMS; do step "$f: $(grep -c "^$f..|$f|$(rows $f)|" "$X") tables with $(rows $f) rows, different contents: $(grep "^$f" "$X" | cut -d'|' -f2- | sort -u | wc -l | tr -d ' ')"; done
  { date; q "select version()"; q "select name || ' = ' || setting || coalesce(' ' || unit, '') from pg_settings where name in ('shared_buffers','huge_pages_status','io_method','autovacuum','jit','data_checksums','default_toast_compression','random_page_cost') order by 1"
    q "$RELS select t, what, pg_relation_size(oid) / 8192 from r where t like '%01' order by 1, 2"
    for f in p z o; do q "select '$f', 'stored bytes', round(avg(pg_column_size(body))), 'in TOAST', count(pg_column_toast_chunk_id(body)), 'of', count(*), string_agg(distinct coalesce(pg_column_compression(body), 'none'), ',') from ${f}01"; done
    for i in s01_pkey s01_k $(for f in p z o; do q "select i.indexrelid::regclass from pg_index i join pg_class c on c.reltoastrelid = i.indrelid where c.relname = '${f}01'"; done); do q "select '$i', 'level', btpo_level, count(*) from (select (bt_page_stats('$i', b::int)).btpo_level from generate_series(1, pg_relation_size('$i') / 8192 - 1) b) x group by 3 order by 3 desc"; done
    P="set enable_seqscan = off; set enable_bitmapscan = off; set max_parallel_workers_per_gather = 0; explain (analyze, buffers, costs off, timing off)"
    q "$P select sum(two) from s01 where k >= 0"; q "$P select sum(k) from s01 where k >= 0"
    P="set max_parallel_workers_per_gather = 0; explain (analyze, buffers, costs off, timing off)"
    q "$P select sum(two) from s01"; for f in p z o; do q "$P select count(*) from ${f}01 where body like 'ab%'"; done; } > "$O/server-pg.txt" 2>&1
  step "CHECK DONE" ;;
drop) gone; kernel "echo 0 > $HP" || true; rm -rf "$WORK/sql" "$WORK/out"; step "dropped $C" ;;
*) echo usage; exit 2 ;;
esac
