# The build image (scripts/linux/Dockerfile, passed as BASE by scripts/linux/package.sh) plus the packaging tools,
# all from Ubuntu's own repositories.
ARG BASE=alkugram-linux
FROM ${BASE}
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      dpkg-dev patchelf desktop-file-utils appstream fakeroot file \
    && rm -rf /var/lib/apt/lists/*
