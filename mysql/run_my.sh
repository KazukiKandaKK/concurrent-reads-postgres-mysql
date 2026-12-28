#!/bin/bash
# In the container: N mysql clients at the same time, client k reads /work/sql/<tag>.<k>.sql.  usage: run_my.sh <tag> <N>
for k in $(seq 0 $(($2 - 1))); do
  { mysql -u${MYU:-root} -N -B -n bench < /work/sql/$1.$k.sql > /work/out/$1.$k.out 2>&1 || echo "$k" >> /work/out/$1.fail; } &
done
wait
[ ! -e /work/out/$1.fail ]
