# The patched build of order/Dockerfile once more, with lz4 (the official image and 19's default compression use it;
# the build of results/ec2f and ec2g had no lz4).  Same tarball, patch and flags; only --with-lz4 is added.
#   docker build -t pgorder:19.0lz4 -f compress/Dockerfile order
FROM postgres:19.0
SHELL ["/bin/bash","-c"]
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends build-essential bison flex perl pkg-config libreadline-dev zlib1g-dev liblz4-dev curl ca-certificates bzip2 patch >/dev/null
RUN mkdir /src && cd /src && curl -sSL -o pg.tar.bz2 https://ftp.postgresql.org/pub/source/v19.0/postgresql-19.0.tar.bz2 \
 && echo "a89fd70efbad6a08c7dbed8d4872e3af30170d9e5ca9dc7906523be95b4e692d  pg.tar.bz2" | sha256sum -c && mkdir order \
 && tar xjf pg.tar.bz2 -C order --strip-components=1
COPY scan-order.patch /src/scan-order.patch
RUN cd /src/order && patch -p1 < ../scan-order.patch
RUN set -e; cd /src/order; \
  ./configure --prefix=/pg --without-icu --with-lz4 CFLAGS="-g -O2 -fstack-protector-strong -fstack-clash-protection -mbranch-protection=standard" LDFLAGS="-Wl,-z,relro -Wl,-z,now" > /src/order.configure.log 2>&1; \
  make -s -j10 > /src/order.make.log 2>&1; make -s install > /src/order.install.log 2>&1; \
  for m in pg_prewarm pg_buffercache pageinspect; do make -s -C contrib/$m install >> /src/order.install.log 2>&1; done; \
  grep -n "warning" /src/order.make.log || true; sha256sum /pg/bin/postgres
RUN mkdir -p /tmp/scantrace && chmod 1777 /tmp/scantrace && chown -R postgres /src/order
ENV PATH=/pg/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
