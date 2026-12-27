#!/bin/bash
# In the container: N psql sessions at the same time, session k reads /work/sql/<tag>.<k>.sql (scripts/orderscan64.py).
# usage: run64.sh <tag> <N>
for k in $(seq 0 $(($2 - 1))); do
  { psql -X -q -At -v ON_ERROR_STOP=1 -d bench -f /work/sql/$1.$k.sql > /work/out/$1.$k.out 2>&1 || echo "$k" >> /work/out/$1.fail; } &
done
wait
[ ! -e /work/out/$1.fail ]
