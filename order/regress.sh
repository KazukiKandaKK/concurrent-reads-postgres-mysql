#!/bin/bash
# In the image pgorder:19.0r (order/Dockerfile): the regression tests with the default settings, then with the block order changed in every session.
# A test may fail there because rows come back in another order; the check is that the sorted lines are the same.
cd /src/order; export PATH=/pg/bin:/usr/bin:/bin
run() {
  echo "== $1"; PGOPTIONS="$2" make -s check > /tmp/c.log 2>&1
  grep -E "^not ok|^# (All|[0-9]+ of) " /tmp/c.log | cut -c1-120
  for t in $(grep "^not ok" /tmp/c.log | sed -E 's/^not ok +[0-9]+ +[+-] +([a-z0-9_.]+).*/\1/'); do
    e=src/test/regress/expected/$t.out; r=src/test/regress/results/$t.out
    if [ "$(sort $e | sha256sum)" = "$(sort $r | sha256sum)" ]; then echo "   $t: same lines, other order"; else
      echo "   $t: DIFFERENT LINES (first 24 after sorting)"; diff <(sort $e) <(sort $r) | grep '^[<>]' | cut -c1-170 | head -n 24; fi
  done
}
run "default settings" ""
run "rotated by 16 in groups of 32" "-c scan_order_mode=1 -c scan_order_key=16"
run "shuffled, seed 7, groups of 32" "-c scan_order_mode=2 -c scan_order_key=7"
run "runs of 4 shuffled, seed 7, groups of 32" "-c scan_order_mode=2 -c scan_order_key=7 -c scan_order_run=4"
