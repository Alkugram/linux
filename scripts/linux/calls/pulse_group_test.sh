#!/bin/sh
# Inside a container of the calls image: a group call on a PulseAudio server whose microphone is a virtual one that
# hears 440 Hz. No program may record from it until the user unmutes, and its own mute switch must stay as it was.
# $1: the folder of alkucalls-group-test, $2: 0 PeerConnection, 1 tgcalls' engine. LD_LIBRARY_PATH leads to the library.
set -eu
pulseaudio --start --exit-idle-time=-1 --disallow-exit >/dev/null 2>&1 || pulseaudio -D --system=false --exit-idle-time=-1
pactl load-module module-null-sink sink_name=mic >/dev/null
pactl load-module module-null-sink sink_name=speaker >/dev/null
pactl set-default-source mic.monitor
pactl set-default-sink speaker
python3 -c "
import math, struct, wave
w = wave.open('/tmp/440.wav', 'wb'); w.setparams((1, 2, 48000, 0, 'NONE', ''))
w.writeframes(b''.join(struct.pack('<h', int(16000 * math.sin(2 * math.pi * 440 * i / 48000))) for i in range(48000 * 60)))"
paplay --device=mic /tmp/440.wav &
"$1/alkucalls-group-test" devices "$2" | while read -r line; do
  case $line in
    open|closed) echo "microphone should be $line: $(pactl list short source-outputs | wc -l) recording, $(pactl get-source-mute mic.monitor)" ;;
    *) echo "$line" ;;
  esac
done
