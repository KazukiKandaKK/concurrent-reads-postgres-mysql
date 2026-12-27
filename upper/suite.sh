#!/bin/bash
# in a throw-away container of pgorder:19.0up, /w is a tmpfs, /o the output directory: the regression suite with one setting
# usage: suite.sh <toast_index_private>
m=$1; cp -a /src/order /w/order && rm -rf /src/order && ln -s /w/order /src/order; cd /src/order || exit 1
su postgres -c "cd /src/order && PATH=/usr/bin:/bin:/usr/sbin:/sbin PGOPTIONS='-c toast_index_private=$m' make check" > /tmp/c.log 2>&1; e=$?
{ echo "toast_index_private=$m exit $e, ok $(grep -cE '^ok' /tmp/c.log), not ok $(grep -cE '^not ok' /tmp/c.log)"; grep -E '^not ok|^# ' /tmp/c.log | tail -12; } | tee /o/check-mode$m.txt
cp src/test/regress/regression.diffs /o/diffs-mode$m.txt 2>/dev/null
[ $e = 0 ] || { tail -4 /tmp/c.log; tail -8 tmp_install/log/install.log 2>/dev/null; }
