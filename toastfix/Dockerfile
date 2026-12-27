# postgres/postgres 9d882c10 (2026-10-19, the newest commit Direct TOAST v15 applies to), three builds with equal flags:
#   /pg-base    that commit
#   /pg-root    + Thomas Munro's "Use ReadRecentBuffer() for btree root page" (one hunk placed by hand)
#   /pg-direct  + Hannu Krosing's Direct TOAST v15, all ten patches
# Every build also has ../order/scan-order.patch (off by default), for the arms with a changed reading order.
FROM postgres:19.0
SHELL ["/bin/bash","-c"]
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends build-essential bison flex perl pkg-config libreadline-dev zlib1g-dev curl ca-certificates bzip2 patch >/dev/null
COPY base.tgz build_one.sh /in/
COPY patches /in/patches
RUN bash /in/build_one.sh base
RUN bash /in/build_one.sh root
RUN bash /in/build_one.sh direct
RUN mkdir -p /tmp/scantrace && chmod 1777 /tmp/scantrace
