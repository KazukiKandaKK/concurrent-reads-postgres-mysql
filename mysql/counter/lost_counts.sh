#!/bin/bash
# Are the searches counted correctly when sessions run at once?  And which plan does the query get without mrr=off?
# usage: lost_counts.sh <image> [VARIANT]    8 tables of repro.sh, 1 then 8 sessions of 8 queries, 3 times
set -u; cd "$(dirname "$0")/../.."; I=$1 V=${2:-}
docker rm -f -v mylost > /dev/null 2>&1
docker run -d --name mylost -e MYSQL_ALLOW_EMPTY_PASSWORD=1 -e VARIANT=$V $I --innodb-buffer-pool-size=1G > /dev/null
for i in $(seq 1 120); do docker logs mylost 2>&1 | grep -q "port: 3306" && break; sleep 1; done; sleep 1
[ -n "$V" ] && docker exec mylost sh -c 'printf "[client]\nsocket=/tmp/mysql.sock\n" > /etc/my.cnf; mkdir -p /etc/mysql; cp /etc/my.cnf /etc/mysql/my.cnf'
docker cp -q mysql/counter/repro.sh mylost:/repro.sh; docker exec mylost bash /repro.sh 8 > /dev/null
docker exec -i mylost bash -s <<'E2'
m() { mysql -uroot -N -B -e "select count from information_schema.innodb_metrics where name = 'adaptive_hash_searches_btree'"; }
q() { echo "SET optimizer_switch = 'mrr=off';"; for r in 1 2 3 4 5 6 7 8; do echo "SELECT SUM(two) FROM t$1 FORCE INDEX (k) WHERE k >= 0;"; done; }
for rep in 1 2 3; do for n in 1 8; do a=$(m); for i in $(seq 1 $n); do q $i | mysql -uroot counter_repro > /dev/null & done; wait; b=$(m); echo "$n sessions: counted $((b - a)) of $((n * 8 * 250000)) lookups"; done; done
echo "-- plan with default optimizer_switch"; mysql -uroot counter_repro -N -B -e "explain format=tree select sum(two) from t1 force index (k) where k >= 0; explain select sum(two) from t1 force index (k) where k >= 0"
E2
docker rm -f -v mylost > /dev/null
