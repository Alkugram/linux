#!/bin/sh
# The packaged client (dist/*.deb of this computer's architecture) in a browser, on this computer only: http://127.0.0.1:8085
#   scripts/linux/try.sh            demo mode: invented chats, nothing is sent; the container gets no account
#   scripts/linux/try.sh account    the signed-in account (accounts/main in the volume): everything done there is real
#   scripts/linux/try.sh stop
# Before the first start with the account its folder is copied to accounts-backup/ in the volume.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
if docker exec alkugram-try sh -c 'touch /tmp/stop; pkill -TERM -x alkugram; for i in 1 2 3 4 5 6 7 8; do pgrep -x alkugram >/dev/null || exit 0; sleep 1; done' 2>/dev/null; then :; fi
docker stop -t 1 alkugram-try >/dev/null 2>&1 || true
[ "${1:-}" != stop ] || exit 0
image=alkugram-linux:$(cksum < "$root/scripts/linux/Dockerfile" | cut -d" " -f1)
how=--demo volume=
if [ "${1:-}" = account ]; then
  how="--dir /build/accounts/main" volume="-v alkugram-linux-build:/build"
  docker run --rm $volume "$image" sh -c 'b=/build/accounts-backup/main; [ -d $b ] || { mkdir -p /build/accounts-backup && cp -a /build/accounts/main $b.part && mv $b.part $b; }'
fi
sleep 1
docker run -d --rm --name alkugram-try --memory=4g --memory-swap=4g -e TZ=Europe/Moscow -p 127.0.0.1:8085:8085 $volume -v "$root/dist":/dist:ro -v "$root/scripts/linux/try.py":/try.py:ro "$image" \
  sh -c "mkdir /pkg && dpkg-deb -x /dist/alkugram_*_\$(dpkg --print-architecture).deb /pkg && exec dbus-run-session -- python3 /try.py 8085 /pkg/usr/bin/alkugram $how" >/dev/null
echo "http://127.0.0.1:8085"
