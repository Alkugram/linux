# The image of tools/package-app/ubuntu-22.04.Dockerfile (built as telegram-linux) with a newer ld: binutils 2.38 of Ubuntu 22.04 loses the sections
# past 65279 in "ld -r --gc-sections", and the Rust library has more than 130000 (keep-c-functions.sh). Built from the
# signed source package of Ubuntu 24.04, so it still needs only the glibc of 22.04.
FROM telegram-linux
RUN echo "deb-src http://archive.ubuntu.com/ubuntu noble main" > /etc/apt/sources.list.d/noble-src.list && apt-get update -qq \
 && mkdir /tmp/s && cd /tmp/s && chmod 777 . && apt-get source --download-only -qq binutils/noble && ls && mkdir src && tar -C src --strip-components=1 -xf binutils_*.orig.tar.* \
 && mkdir b && cd b \
 && ../src/configure --prefix=/usr/local --disable-nls --disable-gprofng --disable-gdb --disable-werror --disable-shared MAKEINFO=true > /tmp/conf.log \
 && (make -j"$(nproc)" MAKEINFO=true all-ld all-binutils > /tmp/make.log 2>&1 || { tail -30 /tmp/make.log; exit 1; }) \
 && install -m 755 ld/ld-new /usr/local/bin/ld && install -m 755 binutils/objcopy /usr/local/bin/objcopy \
 && cd / && rm -rf /tmp/s /tmp/*.log /etc/apt/sources.list.d/noble-src.list /var/lib/apt/lists/* && ld --version | head -1
