#!/bin/bash
# Ordinary reads (sysbench 1.0 oltp_point_select, oltp_read_only) on base, nocount and part, one data directory.
# Six rounds = the six orders of three builds.  Server defaults except the buffer pool and max_connections;
# sysbench runs on the same machine through the unix socket, uniform keys, its other options at the defaults.
# Each run also reads adaptive_hash_searches_btree before and after: searches counted per query.
set -u
cd "$(dirname "$0")/../.."
O=${O:-results/ec2r/sysbench} IMAGE=${IMAGE:-my-fix97} TABLES=${TABLES:-16} ROWS=${ROWS:-1000000} NS=${NS:-64 128} T=${T:-20} POOL=${POOL:-8G}
ROUNDS=${ROUNDS:-"base nocount part  nocount part base  part base nocount  part nocount base  base part nocount  nocount base part"}
mkdir -p "$O"; step() { echo "$(date -u +%H:%M:%SZ) $*"; }
docker image inspect my-sysbench > /dev/null 2>&1 || printf 'FROM debian:trixie-slim\nRUN apt-get update -qq && apt-get install -y -qq --no-install-recommends sysbench > /dev/null\n' | docker build -q -t my-sysbench - > /dev/null || { step "SYSBENCH BUILD FAILED"; exit 1; }
q() { docker exec mysb mysql --socket=/tmp/mysql.sock -uroot -N -B bench -e "$1"; }
gone() { docker stop -t 300 mysb > /dev/null 2>&1; docker rm -f mysb > /dev/null 2>&1; }
sb() { docker run --rm --security-opt seccomp=unconfined --ulimit nofile=65536 -v mysbsock:/tmp my-sysbench sysbench "$@" --db-driver=mysql --mysql-socket=/tmp/mysql.sock --mysql-user=root --mysql-db=bench --tables=$TABLES --table-size=$ROWS --rand-type=uniform; }
up() { gone; docker run -d --name mysb --security-opt seccomp=unconfined --ulimit nofile=65536 -v mysbdata:/var/lib/mysql -v mysbsock:/tmp -e VARIANT=$1 $IMAGE --innodb-buffer-pool-size=$POOL --max-connections=300 > /dev/null
  for i in $(seq 1 180); do docker logs mysb 2>&1 | grep -q "port: 3306" && break; [ -n "$(docker ps -q -f name=mysb)" ] || break; sleep 1; done
  q "select 1" > /dev/null || { step "START FAILED $1: $(docker logs --tail 3 mysb 2>&1 | tr '\n' ' ')"; exit 1; }; }
warm() { for i in $(seq 1 $TABLES); do q "select count(*), sum(length(pad)) from sbtest$i; select count(*), sum(k) from sbtest$i force index (k_$i)" & done; wait; }
M="select count from information_schema.innodb_metrics where name = 'adaptive_hash_searches_btree'"
D="select variable_value from performance_schema.global_status where variable_name = 'Innodb_buffer_pool_reads'"
docker rm -f mysb > /dev/null 2>&1; docker volume rm -f mysbdata mysbsock > /dev/null 2>&1
up base; sb oltp_read_only prepare --threads=$TABLES > "$O/prepare.txt" 2>&1 || { tail -5 "$O/prepare.txt"; step "PREPARE FAILED"; exit 1; }
for i in $(seq 1 $TABLES); do q "analyze table sbtest$i" > /dev/null; done
q "select version(), @@innodb_adaptive_hash_index, @@performance_schema, @@innodb_buffer_pool_size, @@innodb_buffer_pool_instances; select count(*) from sbtest1" > "$O/server.txt"; step "loaded: $(tr '\n\t' '  ' < "$O/server.txt")"
r=0
for v in $ROUNDS; do r=$((r + 1)); k=$(printf "%02d-%s" $r $v); up $v; warm | sort | uniq -c | wc -l > "$O/warm-$k.txt"; L=""
  for w in oltp_point_select oltp_read_only; do for n in $NS; do f="$O/$k-$w-$n.txt"
    a=$(q "$M"); d=$(q "$D"); sb $w run --threads=$n --time=$T > "$f" 2>&1 || step "RUN FAILED $k $w $n"; b=$(q "$M")
    echo "counted $((b - a)) disk $(( $(q "$D") - d ))" >> "$f"
    L="$L ${w#oltp_}-$n $(awk '/queries:/{gsub(/[(]/,"",$3); print $3; exit}' "$f")"; done; done
  step "$k:$L"; done
if [ "${PERF:-0}" = 1 ]; then docker cp -q mysb:/out /out; for v in base part; do up $v; warm > /dev/null
  (sleep 5; perf record -a -g -F 299 -e cycles -o /root/sb-$v.data -- sleep 10 > /dev/null 2>&1) & sb oltp_point_select run --threads=128 --time=$T > "$O/perf-$v.txt" 2>&1; wait
  perf report -f -i /root/sb-$v.data --comm connection --no-children -g none --sort symbol --stdio 2> /dev/null | grep -v '^#' | grep . | head -40 > "$O/perf-$v.sym.txt"; done; step "perf done"; fi
gone; docker volume rm -f mysbdata mysbsock > /dev/null; step "ALL DONE"
