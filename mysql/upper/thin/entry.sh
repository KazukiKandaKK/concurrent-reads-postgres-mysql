#!/bin/bash
# The arguments go to mysqld.  First start: empty root password, database bench.
D=/var/lib/mysql; mkdir -p $D; chown mysql:mysql $D
[ -d $D/mysql ] || { mysqld --no-defaults --user=mysql --datadir=$D --initialize-insecure 2>&1; echo "create database bench;" > /tmp/init.sql; chmod 644 /tmp/init.sql; set -- --init-file=/tmp/init.sql "$@"; }
exec mysqld --no-defaults --user=mysql --datadir=$D --socket=/tmp/mysql.sock "$@"
