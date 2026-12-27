# The official image plus the build of compress/Dockerfile (/pg, patched PostgreSQL 19.0) made on another machine, so that the
# build machine and the test machine run the same binary. pg.tgz is not tracked:
#   docker run --rm --entrypoint tar pgorder:19.0lz4 czf - /pg > compress/thin/pg.tgz
FROM postgres:19.0
ADD pg.tgz /
RUN mkdir -p /tmp/scantrace && chmod 1777 /tmp/scantrace
ENV PATH=/pg/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
