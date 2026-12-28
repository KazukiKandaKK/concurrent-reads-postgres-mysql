#!/bin/bash
# x86, 64 cores: is the slowdown there too, and does it show in ordinary reads?
# 1. mysql/counter/repro.sh on the official 9.7.4 image; 2. the same on 9.7.4 built from source (base, nocount, part);
# 3. sysbench point selects and read-only transactions on the three builds (mysql/counter/run_sysbench.sh).
set -u
cd "$(dirname "$0")/.."
step() { echo "$(date -u +%H:%M:%SZ) $*"; }
R=results/ec2r; mkdir -p $R
{ uname -a; lscpu; head -3 /proc/meminfo; } > $R/host.txt 2>&1
sysctl -w kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0 > /dev/null
command -v perf > /dev/null || DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y linux-tools-aws linux-tools-common > $R/perf-install.txt 2>&1; step "$(perf --version 2>&1)"
docker pull -q mysql:9.7.4 || { step "PULL FAILED"; exit 1; }
bash mysql/counter/official_repro.sh $R/official 64 9.7.4
V=9.7.4; mkdir -p /root/ctx; curl -sfL -o /root/ctx/mysql-$V.tar.gz https://cdn.mysql.com/Downloads/MySQL-9.7/mysql-$V.tar.gz || { step "FETCH FAILED"; exit 1; }
cp mysql/counter/Dockerfile.fix97 /root/ctx/Dockerfile; cp mysql/counter/entry.sh mysql/counter/gate.patch mysql/counter/part.patch /root/ctx/
echo "9188eb1abec42b8ab8bb69948492f06258dd27e6aabd13e2d4c6197dbcde75b2  /root/ctx/mysql-$V.tar.gz" | sha256sum -c || exit 1
docker build --build-arg JOBS=64 -t my-fix97 /root/ctx > $R/build.txt 2>&1 && step "built" || { tail -20 $R/build.txt; step "BUILD FAILED"; exit 1; }
for v in base nocount part; do docker rm -f -v myrep > /dev/null 2>&1; docker run -d --name myrep -e VARIANT=$v my-fix97 --innodb-buffer-pool-size=8G > /dev/null
  for i in $(seq 1 180); do docker logs myrep 2>&1 | grep -q "port: 3306" && break; sleep 1; done; sleep 1
  docker exec myrep sh -c 'printf "[client]\nsocket=/tmp/mysql.sock\n" > /etc/my.cnf; mkdir -p /etc/mysql; cp /etc/my.cnf /etc/mysql/my.cnf'
  docker cp -q mysql/counter/repro.sh myrep:/repro.sh; docker exec myrep bash /repro.sh 64 > $R/repro-$v.txt 2>&1; step "repro $v exit $?: $(tr '\n' ' ' < $R/repro-$v.txt)"; done; docker rm -f -v myrep > /dev/null
PERF=1 O=$R/sysbench bash mysql/counter/run_sysbench.sh > $R/sysbench-driver.out 2>&1; sed 's/ALL DONE/sysbench part done/; s/^/  /' $R/sysbench-driver.out
grep -q "ALL DONE" $R/sysbench-driver.out && step "ALL DONE" || { step "SYSBENCH PART FAILED"; exit 1; }
