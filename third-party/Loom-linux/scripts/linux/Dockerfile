FROM swift:6.4-noble
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      libgtk-4-dev libcairo2-dev libpango1.0-dev libharfbuzz-dev libfontconfig-dev libfreetype-dev \
      libpng-dev zlib1g-dev pkg-config fonts-inter fonts-noto-core fonts-noto-color-emoji \
      libgtk-4-bin xvfb python3-pil \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /loom
RUN mkdir -p /usr/local/lib/loom-pkgconfig \
    && for f in $(grep -l -- -pthread /usr/lib/*/pkgconfig/*.pc /usr/share/pkgconfig/*.pc); do \
         sed 's/ *-pthread//g' "$f" > /usr/local/lib/loom-pkgconfig/$(basename "$f"); \
       done
ENV PKG_CONFIG_PATH=/usr/local/lib/loom-pkgconfig
