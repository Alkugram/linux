#!/bin/sh
# Checks the packages of dist/ in clean containers of the distribution they are for (no Swift, no -dev packages):
#   deb      installs it with its Depends only, starts the app as an ordinary user under Xvfb (--demo), takes a shot,
#            shows what a user without API credentials sees, purges it and compares the file system with before
#   tarball  unpacks and starts it on a system that has GTK but neither FFmpeg nor rlottie
# Shots go to dist/test; the volume alkugram-linux-test-apt keeps the downloaded Ubuntu packages. Run through scripts/linux/package.sh test, or: packaging/test.sh [deb] [tarball]
set -eu

if [ -n "${ALKUGRAM_IN_TEST:-}" ]; then
  export DEBIAN_FRONTEND=noninteractive
  say() { echo "[$1] $2"; }
  bad() { echo "FAILED: $1" >&2; exit 1; }
  # Every file outside the kernel's folders, the test's own and apt's and dpkg's records.
  files() {
    find / -xdev \( -path /proc -o -path /sys -o -path /dev -o -path /out -o -path /dist -o -path /tmp/.X11-unix \) -prune -o -print |
      grep -vE '^/var/(lib/(apt|dpkg)|cache/(apt|debconf|fontconfig|ldconfig)|log)(/|$)|^/tmp/|^/home/tester/\.cache/fontconfig|^/home/tester/\.cache/mesa' | sort
  }
  as_user() { su tester -c "cd /home/tester && export DISPLAY=:9 GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1; $1"; }
  start() { # what, program: a live window, then a shot, then no credentials
    Xvfb :9 -screen 0 1600x1200x24 >/dev/null 2>&1 &
    xvfb=$!
    sleep 1
    as_user "stdbuf -oL $2 --demo --x11-identity & pid=\$!; n=0; until grep -q 'x11 window' /tmp/live || [ \$n -ge 120 ]; do sleep 1; n=\$((n+1)); done; echo window after \$n s; sleep 10; kill -0 \$pid && echo alive 10 s later; grep -oE '/[^ ]*\.so[^ ]*' /proc/\$pid/maps | sort -u > /tmp/maps; kill \$pid; wait" >/tmp/live 2>&1 || true
    grep -v libEGL /tmp/live | head -20
    grep -q 'x11 window' /tmp/live || bad "no window"
    say "$1" "runs with $(grep -c /alkugram/ /tmp/maps) libraries of its own: $(grep /alkugram/ /tmp/maps | xargs -n1 basename | tr '\n' ' ')"
    as_user "timeout 300 $2 --demo --width 1100 --height 720 --shot /tmp/shot.png" 2>&1 | grep -v libEGL || true
    [ -s /tmp/shot.png ] || bad "no shot"
    cp /tmp/shot.png "/out/$1.png"
    say "$1" "shot: $(wc -c < /tmp/shot.png) bytes"
    if [ -n "$(find /usr/lib/alkugram /home/tester -name libalkucalls.so 2>/dev/null)" ]; then
      as_user "timeout 240 $2 --demo --call-demo live --call-info --shot /tmp/call.png" > /tmp/calls 2>&1 || true
      grep -q 'call engine: versions' /tmp/calls || { cat /tmp/calls; bad "the call engine does not open"; }
      say "$1" "$(grep -o 'call engine: .*' /tmp/calls)"
    else say "$1" "packed without a call engine"; fi
    code=0
    has=$(as_user "$2 --built-in-keys" 2>/dev/null | grep -o 'built-in keys: .*' || true)
    say "$1" "${has:-built-in keys: no answer}"
    # With its keys an ordinary start would connect: to Telegram and to AlkuGram's servers. Tests do not.
    [ "$has" = "built-in keys: there" ] || as_user "timeout 20 $2" > /tmp/none 2>&1 || code=$?
    [ "$has" = "built-in keys: there" ] || say "$1" "without api.json: exit code $code, says: $(grep -v libEGL /tmp/none)"
    kill $xvfb
    rm -f /tmp/shot.png /tmp/live /tmp/none /tmp/maps
  }
  useradd -m tester
  rm -f /etc/apt/apt.conf.d/docker-clean # keeps the downloads in the cache volume
  apt-get update -qq
  # Two of these containers may run at once: they take turns at the shared download cache.
  quiet() { flock /var/cache/apt/archives/turn "$@" > /tmp/apt.log 2>&1 || { tail -30 /tmp/apt.log; bad "$*"; }; }
  [ -z "$(find / -xdev -name api.json -not -path '/proc/*' 2>/dev/null)" ] || bad "api.json in the container"
  case $1 in
    deb)
      deb=$(ls /dist/alkugram_*_"$(dpkg --print-architecture)".deb)
      quiet apt-get install -y --no-install-recommends xvfb
      quiet apt-get satisfy -y --no-install-recommends "$(dpkg-deb -f "$deb" Depends)"
      say deb "-dev packages installed: $(dpkg-query -W -f '${Package}\n' | grep -- '-dev$' | tr '\n' ' '); swift: $(command -v swift || echo none)"
      files > /tmp/before
      quiet apt-get install -y --no-install-recommends "$deb"
      say deb "installed $(dpkg-query -W alkugram), $(dpkg -L alkugram | wc -l) paths; dpkg --verify: $(dpkg --verify alkugram && echo ok)"
      start deb alkugram
      quiet apt-get purge -y alkugram
      files > /tmp/after
      if diff /tmp/before /tmp/after > /tmp/left; then say deb "removed: the file system is as before"
      else say deb "left after removal:"; cat /tmp/left; fi
      if grep '^> ' /tmp/left | grep -v '^> /home/tester/'; then bad "files left outside the user's home"; fi
      say deb "left in /tmp: $(find /tmp -iname '*alkugram*' | tr '\n' ' ')"
      ;;
    tarball)
      quiet apt-get install -y --no-install-recommends xvfb libgtk-4-1 libpulse0 fonts-inter tzdata
      say tarball "system FFmpeg or rlottie: $(ldconfig -p | grep -cE 'libavcodec|libavformat|librlottie' || true)"
      su tester -c "cd /home/tester && tar xzf /dist/alkugram-*-linux-$(uname -m).tar.gz"
      start tarball "/home/tester/$(cd /home/tester && ls -d alkugram-*)/bin/alkugram"
      ;;
  esac
  echo "PASSED: $1"
  exit 0
fi

root=$(cd "$(dirname "$0")/../../.." && pwd)
engine=${ALKUGRAM_CONTAINER:-docker}
image=${ALKUGRAM_TEST_IMAGE:-ubuntu:24.04}
platform=
[ -z "${ALKUGRAM_PLATFORM:-}" ] || platform="--platform $ALKUGRAM_PLATFORM"
mkdir -p "$root/dist/test"

[ $# -gt 0 ] || set -- deb tarball
for what; do
  $engine run --rm $platform -e ALKUGRAM_IN_TEST=1 -v "$root/dist":/dist:ro -v "$root/dist/test":/out \
    -v alkugram-linux-test-apt:/var/cache/apt/archives \
    -v "$root/scripts/linux/packaging/test.sh":/dist-test.sh:ro "$image" sh /dist-test.sh "$what"
done
