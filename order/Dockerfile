# PostgreSQL 19.0 built twice from the same tarball with the same flags, on top of the official image:
#   /pg-stock  as released
#   /pg        with scan-order.patch (block order inside a group, position trace); all settings default to off
# Compiler flags are the ones of the Debian package (pg_config --configure) without the optional libraries.
FROM postgres:19.0
SHELL ["/bin/bash","-c"]
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends build-essential bison flex perl pkg-config libreadline-dev zlib1g-dev curl ca-certificates bzip2 patch >/dev/null
RUN mkdir /src && cd /src && curl -sSL -o pg.tar.bz2 https://ftp.postgresql.org/pub/source/v19.0/postgresql-19.0.tar.bz2 \
 && echo "a89fd70efbad6a08c7dbed8d4872e3af30170d9e5ca9dc7906523be95b4e692d  pg.tar.bz2" | sha256sum -c && mkdir stock order \
 && tar xjf pg.tar.bz2 -C stock --strip-components=1 && tar xjf pg.tar.bz2 -C order --strip-components=1
COPY scan-order.patch /src/scan-order.patch
RUN cd /src/order && patch -p1 < ../scan-order.patch
RUN set -e; for t in stock order; do p=/pg; [ $t = stock ] && p=/pg-stock; cd /src/$t; \
  ./configure --prefix=$p --without-icu CFLAGS="-g -O2 -fstack-protector-strong -fstack-clash-protection -mbranch-protection=standard" LDFLAGS="-Wl,-z,relro -Wl,-z,now" > /src/$t.configure.log 2>&1; \
  make -s -j10 > /src/$t.make.log 2>&1; make -s install > /src/$t.install.log 2>&1; \
  for m in pg_prewarm pg_buffercache; do make -s -C contrib/$m install >> /src/$t.install.log 2>&1; done; done; \
  grep -n "warning" /src/order.make.log || true; sha256sum /pg/bin/postgres /pg-stock/bin/postgres
RUN mkdir -p /tmp/scantrace && chmod 1777 /tmp/scantrace && chown -R postgres /src/order
ENV PATH=/pg/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
