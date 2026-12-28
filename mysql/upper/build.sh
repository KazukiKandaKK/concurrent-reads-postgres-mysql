#!/bin/bash
# MySQL 9.7.4 with upper-private-mysql.patch, built from the released source in a container; the result is packed as thin/my.tgz.
# Needs Docker, curl, about 4 GB of disk in mysql/upper/build (delete it afterwards) and 2 GB of memory per job.
# usage: build.sh [jobs]
set -eu
cd "$(dirname "$0")"
V=9.7.4 J=${1:-$(getconf _NPROCESSORS_ONLN)}
SHA=9188eb1abec42b8ab8bb69948492f06258dd27e6aabd13e2d4c6197dbcde75b2
mkdir -p build; T=build/mysql-$V.tar.gz
[ -e $T ] || curl -fL -o $T https://cdn.mysql.com/Downloads/MySQL-9.7/mysql-$V.tar.gz
docker run --rm -v "$PWD/build:/b" -v "$PWD/upper-private-mysql.patch:/p.patch:ro" -e V=$V -e J=$J -e SHA=$SHA debian:trixie-slim bash -euc '
  apt-get update -qq; apt-get install -y -qq --no-install-recommends g++ make cmake bison pkg-config patch libssl-dev libncurses-dev libtirpc-dev rpcsvc-proto libcurl4-openssl-dev libudev-dev libaio-dev perl ca-certificates > /dev/null
  cd /b; echo "$SHA  mysql-$V.tar.gz" | sha256sum -c
  rm -rf mysql-$V bld my; tar xzf mysql-$V.tar.gz; patch -d mysql-$V -p1 < /p.patch
  mkdir bld; cd bld
  cmake /b/mysql-$V -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_CXX_FLAGS_RELWITHDEBINFO="-O2 -DNDEBUG" -DCMAKE_C_FLAGS_RELWITHDEBINFO="-O2 -DNDEBUG" -DWITH_UNIT_TESTS=OFF -DWITH_ROUTER=OFF -DWITH_MYSQLX=OFF -DWITH_NDB=OFF -DWITH_AUTHENTICATION_CLIENT_PLUGINS=OFF -DCMAKE_INSTALL_PREFIX=/my > /b/cmake.log 2>&1 || { tail -30 /b/cmake.log; exit 1; }
  make -j$J mysqld mysql > /b/make.log 2>&1 || { grep -n "error" /b/make.log | head; tail -20 /b/make.log; exit 1; }
  mkdir -p /b/my/bin /b/my/lib; cp runtime_output_directory/mysqld runtime_output_directory/mysql /b/my/bin/
  find . \( -name "libprotobuf-lite.so*" -o -name "libabsl_*.so*" -o -name "libicu*.so*" \) -exec cp -a {} /b/my/lib/ \;
  tar czf /b/my.tgz -C /b my'
mv build/my.tgz thin/my.tgz; ls -la thin/my.tgz
