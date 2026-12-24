// The microphones, speakers and cameras of this computer, for Settings ▸ General ▸ Calls. Only lists: nothing is opened for
// sound or pictures.
#ifndef ALKUDEVICES_H
#define ALKUDEVICES_H

/// Told each device before the function returns; `standard` marks the system's own choice.
typedef void (*am_device)(void *user, const char *id, const char *name, int standard);
/// PulseAudio's sources (without the monitors of speakers) or sinks: the server's name of each and what it calls it. Waits
/// for the server, `timeout` milliseconds at most. 0, or -1 without a server.
int am_audio_devices(int input, int timeout, void *user, am_device found);
/// V4L2's cameras: the path of each, its name, and its place on the bus as `id` when `bus` is set (what WebRTC calls it).
int am_cameras(int bus, void *user, am_device found);

#endif
