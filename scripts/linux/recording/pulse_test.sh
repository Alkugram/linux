#!/bin/sh
# Recording and playback through a real PulseAudio server with virtual devices: the sink "mic" plays 440 Hz and its
# monitor is the default microphone; the sink "speaker" is the default output. Run on the host after
# `scripts/linux/run.sh scripts/linux/build.sh`. The server runs in a container of the calls image (it has pulseaudio),
# the tests (RecordingPulseTests) in the build container on its network; both containers are removed at the end.
set -eu
root=$(cd "$(dirname "$0")/../../.." && pwd)
image=${ALKUGRAM_PULSE_IMAGE:-alkugram-calls:$(cksum < "$root/scripts/linux/calls/Dockerfile" | cut -d" " -f1)}
name=alkugram-recording-pulse-$$
trap 'docker rm -f "$name" >/dev/null 2>&1 || true' EXIT INT TERM
docker run -d --rm --name "$name" "$image" sh -c '
  cat > /tmp/tone.py <<PY
import math, struct, sys
# 440 Hz without a seam: 11 periods are 1200 samples. A looped file would have a gap at each start.
part = b"".join(struct.pack("<h", int(12000 * math.sin(2 * math.pi * 440 * i / 48000))) for i in range(1200)) * 20
while True: sys.stdout.buffer.write(part)
PY
  pulseaudio -D --exit-idle-time=-1 --disallow-exit
  pactl load-module module-null-sink sink_name=mic
  pactl load-module module-null-sink sink_name=speaker
  pactl set-default-source mic.monitor
  pactl set-default-sink speaker
  pactl load-module module-native-protocol-tcp auth-anonymous=1 listen=127.0.0.1
  pactl load-module module-cli-protocol-tcp port=4712 listen=127.0.0.1
  python3 /tmp/tone.py | paplay --device=mic --raw --format=s16le --rate=48000 --channels=1 --latency-msec=500' >/dev/null
sleep 4
ALKUGRAM_RUN_ARGS="${ALKUGRAM_RUN_ARGS:-} --network container:$name -e PULSE_SERVER=tcp:127.0.0.1:4713 -e ALKUGRAM_PULSE_TEST=4712" \
  "$root/scripts/linux/run.sh" 'timeout 300 swift test --scratch-path "$ALKUGRAM_SCRATCH" --filter RecordingPulseTests 2>&1 | grep -E "error|Test Case|Executed|skipped"'
