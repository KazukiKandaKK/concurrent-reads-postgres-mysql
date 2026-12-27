#!/bin/bash
# build one tree, run the regression suite on it, keep the summary, drop the source: build_one.sh <base|root|direct>
set -eu
t=$1; O=/results/$t; mkdir -p $O /src; cd /src; mkdir $t; tar xzf /in/base.tgz -C $t --strip-components=1; cd $t
case $t in
root) patch -s -p1 < /in/patches/root-0002-on-9d882c10.patch ;;
direct) for f in /in/patches/v15-*.patch; do patch -s -p1 < $f; done ;;
esac
patch -s -p1 < /in/patches/scan-order.patch
find . -name '*.rej' | grep . && exit 1
./configure --prefix=/pg-$t --without-icu CFLAGS="-g -O2 -fstack-protector-strong -fstack-clash-protection -mbranch-protection=standard" LDFLAGS="-Wl,-z,relro -Wl,-z,now" > $O/configure.log 2>&1
make -s -j10 > $O/make.log 2>&1; make -s install > $O/install.log 2>&1
for m in pg_prewarm pg_buffercache pageinspect amcheck; do make -s -C contrib/$m install >> $O/install.log 2>&1; done
grep -n "warning:" $O/make.log || true
/pg-$t/bin/postgres --version; sha256sum /pg-$t/bin/postgres
chown -R postgres /src/$t
su postgres -c "make check" > $O/check.log 2>&1 && echo "$t: suite passed" || echo "$t: SUITE FAILED"
grep -E '^not ok|# All|tests failed|# .*of' $O/check.log | tail -20 || true
cp src/test/regress/regression.diffs $O/ 2>/dev/null || true
cd /; rm -rf /src/$t
