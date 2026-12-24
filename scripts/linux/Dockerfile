# Loom's Linux build image (Loom-linux/scripts/linux/Dockerfile) plus what TDLib needs, and the media decoders:
# FFmpeg's libraries (GIFs, videos, video stickers, voice), rlottie (animated stickers) and PulseAudio's client.
FROM swift:6.4-noble
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      libgtk-4-dev libcairo2-dev libpango1.0-dev libharfbuzz-dev libfontconfig-dev libfreetype-dev \
      libpng-dev zlib1g-dev pkg-config fonts-inter fonts-noto-core fonts-noto-color-emoji \
      libgtk-4-bin xvfb python3-pil \
      cmake ninja-build gperf libssl-dev git ca-certificates \
      libavformat-dev libavcodec-dev libavutil-dev libswscale-dev libswresample-dev librlottie-dev libpulse-dev \
    && rm -rf /var/lib/apt/lists/*
RUN mkdir -p /usr/local/lib/loom-pkgconfig \
    && for f in $(grep -l -- -pthread /usr/lib/*/pkgconfig/*.pc /usr/share/pkgconfig/*.pc); do \
         sed 's/ *-pthread//g' "$f" > /usr/local/lib/loom-pkgconfig/$(basename "$f"); \
       done
# WebKitGTK for bots' mini apps: opened at run time (Sources/CAlkuWeb), so nothing links to it and only the library is here.
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends libwebkitgtk-6.0-4 \
    && rm -rf /var/lib/apt/lists/*
ENV PKG_CONFIG_PATH=/usr/local/lib/loom-pkgconfig
WORKDIR /app
