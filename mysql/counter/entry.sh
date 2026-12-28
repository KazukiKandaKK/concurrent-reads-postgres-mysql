#!/bin/bash
# VARIANT=base|nocount; the arguments go to mysqld.  First start: empty root password, database bench.
D=/var/lib/mysql; chown mysql:mysql $D
M="/out/$VARIANT/mysqld --no-defaults --user=mysql --datadir=$D"; ln -sf /out/mysql /usr/local/bin/mysql
[ -d $D/mysql ] || { /out/$VARIANT/mysqld --no-defaults --user=mysql --datadir=$D --initialize-insecure 2>&1; echo "create database bench;" > /tmp/init.sql; chmod 644 /tmp/init.sql; set -- --init-file=/tmp/init.sql "$@"; }
mkdir -p /var/run/mysqld; exec $M --socket=/tmp/mysql.sock "$@"
