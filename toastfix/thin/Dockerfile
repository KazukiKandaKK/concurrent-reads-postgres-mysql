# The three builds of ../Dockerfile, made on another machine, on the official image, so both machines run the same binaries.
# pg.tgz is not tracked: docker run --rm --entrypoint tar pgtoastfix czf - /pg-base /pg-root /pg-direct > pg.tgz
FROM postgres:19.0
ADD pg.tgz /
RUN mkdir -p /tmp/scantrace && chmod 1777 /tmp/scantrace
