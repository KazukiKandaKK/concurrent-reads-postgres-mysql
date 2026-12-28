#!/bin/bash
# usage: ./repro.sh 64    (drops and recreates the database counter_repro)
set -e
N=${1:-64}; MYSQL=${MYSQL:-mysql -uroot}; DB=counter_repro
$MYSQL -e "DROP DATABASE IF EXISTS $DB; CREATE DATABASE $DB"
$MYSQL $DB <<'SQL'
SET cte_max_recursion_depth = 250000;
CREATE TABLE t1 (id INT PRIMARY KEY, k INT NOT NULL, two INT NOT NULL, pad CHAR(80) NOT NULL, KEY (k));
INSERT INTO t1
WITH RECURSIVE n (i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < 249999)
SELECT i, (i * 154509 + 7) % 250000, i % 2, REPEAT('x', 80) FROM n;
SQL
for i in $(seq 2 $N); do $MYSQL $DB -e "CREATE TABLE t$i LIKE t1; INSERT INTO t$i SELECT * FROM t1"; done
q() {  # table, repeats
  echo "SET optimizer_switch = 'mrr=off';"
  for r in $(seq 1 $2); do echo "SELECT SUM(two) FROM t$1 FORCE INDEX (k) WHERE k >= 0;"; done
}
for i in $(seq 1 $N); do $MYSQL $DB -e "ANALYZE TABLE t$i" > /dev/null; q $i 1 | $MYSQL $DB > /dev/null; done
for n in 1 $N 1 $N; do
  s=$(date +%s%N)
  for i in $(seq 1 $n); do q $i 8 | $MYSQL $DB > /dev/null & done; wait
  echo "$n sessions: $(( ($(date +%s%N) - s) / 8000000 )) ms per query (wall clock / 8)"
done
