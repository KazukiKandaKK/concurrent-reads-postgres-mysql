#!/bin/bash
# The server for myscan.py: official mysql image, TABLES tables per form, everything in the buffer pool on 2 MB pages.
#   s  short rows (16 Wisconsin columns), primary key id, secondary index on k (a permutation of id)
#   p  the same columns plus 3,900 bytes of English: stays in the row        o  plus 16,000 bytes: moved out of the row
# The pool is filled by the load itself; the server is not restarted between load and measurement.
# usage: mysql_up.sh load | check | drop
set -eu
cd "$(dirname "$0")/.."
C=${CONTAINER:-myscan}; IMG=${IMG:-mysql:8.4.13}; VOL=${C}data
: "${TABLES:=64}" "${PAR:=16}" "${O:=results/ec2l}" "${WORK:=$HOME/mywork}" "${POOL:=96G}" "${HPAGES:=52000}"
: "${RS:=250000}" "${RP:=49152}" "${RO:=24576}"
FORMS="${FORMS:-s p o}"
COLS="id int not null, k int not null, unique1 int, unique2 int, two int, four int, ten int, twenty int, hundred int, thousand int, twothousand int, fivethous int, tenthous int, odd int, even int, stringu1 varchar(8), stringu2 varchar(8), string4 varchar(8)"
mkdir -p "$O"
step() { echo "$(date '+%H:%M:%S') $*"; }
q() { docker exec $C mysql -uroot -N -B bench -e "$1"; }
kernel() { docker run --rm --privileged alpine:3.22 sh -c "$1"; }
HP=/sys/kernel/mm/hugepages/hugepages-2048kB/nr_hugepages
gone() { docker stop -t 300 $C >/dev/null 2>&1 || true; docker rm -f -v $C >/dev/null 2>&1 || true; docker volume rm -f $VOL >/dev/null 2>&1 || true; }
rows() { case $1 in s) echo $RS ;; p) echo $RP ;; o) echo $RO ;; esac; }

case $1 in
load)
  gone; mkdir -p "$WORK/sql" "$WORK/out"; chmod 1777 "$WORK" "$WORK/sql" "$WORK/out"; cp mysql/run_my.sh "$WORK/run.sh"
  W=scripts/gen_wisc.py
  python3 $W $RS "$WORK/w" && python3 mysql/gen_rows.py "$WORK/w" "$WORK/s.txt" $RS
  python3 $W $RP "$WORK/w" && python3 compress/gen_book.py rows compress/pool.txt "$WORK/w" "$WORK/b" 3900 && python3 mysql/gen_rows.py "$WORK/b" "$WORK/p.txt" $RP
  python3 $W $RO "$WORK/w" && python3 compress/gen_book.py rows compress/pool.txt "$WORK/w" "$WORK/b" 16000 && python3 mysql/gen_rows.py "$WORK/b" "$WORK/o.txt" $RO
  rm -f "$WORK/w" "$WORK/b"; chmod 644 "$WORK"/*.txt
  GOT=$(kernel "sync; echo 3 > /proc/sys/vm/drop_caches; echo 1 > /proc/sys/vm/compact_memory; echo $HPAGES > $HP; cat $HP"); step "2 MB pages: wanted $HPAGES, reserved $GOT"; [ "$GOT" = "$HPAGES" ] || exit 1
  docker run -d --name $C --cap-add IPC_LOCK --cap-add SYS_NICE --ulimit memlock=-1 --ulimit nofile=65536 --security-opt seccomp=unconfined -v $VOL:/var/lib/mysql -v "$WORK:/work" -e MYSQL_ALLOW_EMPTY_PASSWORD=1 -e MYSQL_DATABASE=bench $IMG \
    --innodb-buffer-pool-size=$POOL --large-pages=ON --secure-file-priv=/work --max-connections=300 --skip-log-bin --innodb-doublewrite=OFF \
    --innodb-flush-method=O_DIRECT --innodb-io-capacity=8000 --innodb-io-capacity-max=16000 --innodb-buffer-pool-load-at-startup=OFF --innodb-buffer-pool-dump-at-shutdown=OFF >/dev/null
  for i in $(seq 1 180); do docker logs $C 2>&1 | grep -q "port: 3306" && break; sleep 1; done; q "select version()" >/dev/null
  q "alter instance disable innodb redo_log"
  step "load, $PAR tables at a time"; pids=""; n=0
  for f in $FORMS; do for i in $(seq 1 $TABLES); do
    t=$(printf "$f%02d" $i)
    B=""; [ $f = s ] || B=", body text character set latin1 collate latin1_bin"
    q "create table $t ($COLS$B, primary key (id)) engine=innodb row_format=dynamic stats_persistent=1 character set latin1 collate latin1_bin; load data infile '/work/$f.txt' into table $t character set latin1; $([ $f = s ] && echo "alter table $t add index k (k);") analyze table $t" > "$WORK/out/load.$t" 2>&1 & pids="$pids $!"; n=$((n + 1))
    [ $((n % PAR)) = 0 ] && { for p in $pids; do wait $p || { echo "LOAD FAILED"; grep -h ERROR "$WORK"/out/load.*; exit 1; }; done; pids=""; }
  done; done
  for p in $pids; do wait $p || { echo "LOAD FAILED"; grep -h ERROR "$WORK"/out/load.*; exit 1; }; done
  rm -f "$WORK"/*.txt "$WORK"/out/load.*; step "loaded; waiting for the last dirty pages"
  q "set global innodb_max_dirty_pages_pct = 0; set global innodb_max_dirty_pages_pct_lwm = 0"
  for i in $(seq 1 900); do D=$(q "select variable_value from performance_schema.global_status where variable_name = 'Innodb_buffer_pool_pages_dirty'"); [ "$D" -lt 50 ] && break; sleep 1; done
  step "LOAD DONE, dirty pages $D" ;;
check)
  X="$O/check.txt"; : > "$X"
  for f in $FORMS; do for i in $(seq 1 $TABLES); do t=$(printf "$f%02d" $i)
    B="0"; [ $f = s ] || B="sum(crc32(body)), sum(length(body)), sum(body like 'ab%'), sum(body like '%needle%')"
    F=""; [ $f = s ] && F="; select 'k', count(*), sum(two), sum(k) from $t force index (k) where k >= 0"
    q "select '$f', count(*), sum(two), sum(k), sum(crc32(concat_ws(',', id, k, unique1, stringu1, string4))), $B from $t$F" | sed "s/^/$t /" >> "$X" & [ $((i % PAR)) = 0 ] && wait
  done; wait; done
  for f in $FORMS; do step "$f: $(grep "^$f" "$X" | grep -c "	$(rows $f)	") tables with $(rows $f) rows (index k counted apart), different contents: $(grep "^$f" "$X" | cut -d' ' -f2- | grep "^$f" | sort -u | wc -l | tr -d ' ')"; done
  { date; q "select version()"; q "show global variables where variable_name in ('innodb_buffer_pool_size','innodb_buffer_pool_instances','large_pages','innodb_adaptive_hash_index','performance_schema','innodb_page_size','innodb_sync_spin_loops','innodb_spin_wait_delay','innodb_change_buffering','transaction_isolation','log_bin')"
    q "show global status like 'Innodb_buffer_pool_%'"
    q "select left(name, 7), space_type, file_size from information_schema.innodb_tablespaces where name like 'bench/%01'"
    q "select table_name, index_name, stat_name, stat_value, stat_description from mysql.innodb_index_stats where table_name like '%01'"
    q "analyze table s01, p01, o01"; q "explain select sum(two) from s01"; q "set optimizer_switch='mrr=off'; explain select sum(two) from s01 force index (k) where k >= 0"; q "explain select sum(k) from s01 force index (k)"; q "explain select count(*) from o01 where body like 'ab%'"
    docker exec $C sh -c "grep -i huge /proc/meminfo; sha256sum /usr/sbin/mysqld"; docker logs $C 2>&1 | grep -i "large\|huge\|warn" | tail -5; } > "$O/server.txt" 2>&1
  for f in $FORMS; do echo "== ${f}01"; docker exec $C cat /var/lib/mysql/bench/${f}01.ibd | python3 mysql/ibd_levels.py; done > "$O/levels.txt"
  M=$(kernel "grep HugePages_Free /proc/meminfo" | tr -dc 0-9); R=$(q "select variable_value from performance_schema.global_status where variable_name = 'Innodb_buffer_pool_pages_free'")
  step "CHECK DONE, 2 MB pages still free $M of $HPAGES, free pool pages $R"
  [ "$R" -gt 1000 ] ;;
drop) gone; kernel "echo 0 > $HP" || true; rm -rf "$WORK/sql" "$WORK/out"; step "dropped $C" ;;
*) echo usage; exit 2 ;;
esac
