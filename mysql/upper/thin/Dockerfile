# MySQL 9.7.4 with upper-private-mysql.patch, made by ../build.sh.
# my.tgz (mysqld, mysql, the bundled libraries) is not in the repository.
FROM debian:trixie-slim
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends libssl3t64 libncurses6 libtirpc3t64 libcurl4t64 libudev1 libaio1t64 libstdc++6 > /dev/null; useradd -r mysql
ADD my.tgz /
ENV LD_LIBRARY_PATH=/my/lib PATH=/my/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
RUN ! ldd /my/bin/mysqld /my/bin/mysql | grep "not found"
COPY entry.sh /entry.sh
ENTRYPOINT ["bash", "/entry.sh"]
