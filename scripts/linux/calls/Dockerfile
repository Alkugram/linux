# Builds the call engine (libalkucalls.so: tgcalls on WebRTC) for scripts/linux/build-calls.sh. A separate image from
# the app's: WebRTC compiles with clang and libc++ only, and libc++ is linked statically into the one library.
# FFmpeg's and libjpeg's versions are the app image's (Ubuntu 24.04), which the library loads at run time.
FROM ubuntu:24.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      clang-18 lld-18 llvm-18 libc++-18-dev libc++abi-18-dev cmake ninja-build meson nasm make pkg-config python3 \
      zlib1g-dev libjpeg-turbo8-dev libavcodec-dev libavutil-dev libpulse-dev libasound2-dev \
      pulseaudio pulseaudio-utils ca-certificates \
    && rm -rf /var/lib/apt/lists/*
ENV CC=clang-18 CXX=clang++-18
