#!/bin/bash
# repro.sh on official images, everything at the server's default except an 8 GB buffer pool.
# usage: official_repro.sh <out dir> <tables> <tag>...
set -u
cd "$(dirname "$0")/../.."; O=$1 N=$2; shift 2; mkdir -p "$O"
for t in "$@"; do docker rm -f -v myrep > /dev/null 2>&1
  docker run -d --name myrep -e MYSQL_ALLOW_EMPTY_PASSWORD=1 mysql:$t --innodb-buffer-pool-size=${RPOOL:-8G} > /dev/null
  for i in $(seq 1 180); do docker logs myrep 2>&1 | grep -q "port: 3306" && break; sleep 1; done; sleep 1
  { docker exec myrep mysql -uroot -N -B -e "select version(), @@version_comment, @@innodb_adaptive_hash_index, @@innodb_buffer_pool_size, @@innodb_buffer_pool_instances"; docker image inspect mysql:$t --format '{{index .RepoDigests 0}}'; docker exec myrep sha256sum /usr/sbin/mysqld; } > "$O/server-$t.txt" 2>&1
  docker cp -q mysql/counter/repro.sh myrep:/repro.sh; docker exec myrep bash /repro.sh $N > "$O/repro-$t.txt" 2>&1; e=$?
  c() { docker exec myrep mysql -uroot -N -B -e "select count from information_schema.innodb_metrics where name = 'adaptive_hash_searches_btree'"; }
  a=$(c); docker exec myrep mysql -uroot counter_repro -e "set optimizer_switch='mrr=off'; select sum(two) from t1 force index (k) where k >= 0; explain format=tree select sum(two) from t1 force index (k) where k >= 0" > "$O/plan-$t.txt" 2>&1; b=$(c)
  echo "one query counted $((b - a)), pages read from disk since start $(docker exec myrep mysql -uroot -N -B -e "select variable_value from performance_schema.global_status where variable_name = 'Innodb_buffer_pool_reads'")" >> "$O/server-$t.txt"
  echo "$(date -u +%H:%M:%SZ) official $t exit $e: $(head -1 "$O/server-$t.txt" | tr '\t' ' ') | $(tr '\n' ' ' < "$O/repro-$t.txt")"
done; docker rm -f -v myrep > /dev/null
