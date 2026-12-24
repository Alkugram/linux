#!/bin/sh
# Inside a container of the calls image with pulseaudio, pulseaudio-utils and sox: a call through a PulseAudio server
# with two virtual sinks. "mic" plays 440 Hz and its monitor is the caller's microphone; "speaker" is the caller's
# output (the engine numbers devices: #0 default, #1 mic, #2 speaker), whose monitor is recorded and searched for the callee's 1000 Hz.
set -eu
arch=$(uname -m)
pulseaudio --start --exit-idle-time=-1 --disallow-exit >/dev/null 2>&1 || pulseaudio -D --system=false --exit-idle-time=-1
pactl load-module module-null-sink sink_name=mic sink_properties=device.description=Mic >/dev/null
pactl load-module module-null-sink sink_name=speaker sink_properties=device.description=Speaker >/dev/null
pactl set-default-source mic.monitor
sox -n -r 48000 -c 2 -b 16 /tmp/440.wav synth 25 sine 440 vol 0.5
paplay --device=mic /tmp/440.wav &
timeout 14 parec --device=speaker.monitor --file-format=wav /tmp/heard.wav &
LD_LIBRARY_PATH=/build/calls-engine/$arch/lib /build/calls-engine/work/$arch/engine/alkucalls-test devices "" "#2"
sleep 3
level() { sox /tmp/heard.wav -n trim 5 4 sinc "$1" stat 2>&1 | awk '/RMS.*amplitude/ {print $3}'; }
echo "speaker: RMS at 1000 Hz $(level 950-1050), at 440 Hz $(level 400-480)"
