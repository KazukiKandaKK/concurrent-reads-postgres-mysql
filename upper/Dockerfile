# The build of compress/Dockerfile (PostgreSQL 19.0, scan-order.patch, lz4; source tree still in /src/order) plus
# upper-private.patch: a session may search a TOAST index in its own copies of the pages above the leaves.
#   docker build -t pgorder:19.0up upper
FROM pgorder:19.0lz4
COPY upper-private.patch /src/upper-private.patch
RUN set -e; cd /src/order; patch -p1 < ../upper-private.patch; \
  make -s -j10 > /src/upper.make.log 2>&1 || { tail -30 /src/upper.make.log; exit 1; }; make -s install > /src/upper.install.log 2>&1; \
  for m in pg_prewarm pg_buffercache pageinspect; do make -s -C contrib/$m install >> /src/upper.install.log 2>&1; done; \
  grep -n "warning" /src/upper.make.log || true; chown -R postgres /src/order; sha256sum /pg/bin/postgres
