// AlkuGram for Linux: the sound of a live stream, which comes in short files that play one after another without a gap.
#ifndef ALKUSTREAM_H
#define ALKUSTREAM_H
#include <stdint.h>

/// A file in memory only; -1 when it cannot be made. The caller closes it.
int am_memory_file(const void *data, long size);

typedef struct am_sound am_sound;
am_sound *am_sound_create(void);
/// Decodes a part's sound to 16-bit stereo at 48 kHz, keeping the codec's state from the part before. Returns the number of
/// samples per channel (0: no sound); `samples` stays valid until the next call.
int am_sound_decode(am_sound *sound, const char *path, const int16_t **samples);
/// Opens the output (`device` NULL: the system's) with about `latency` milliseconds of sound in it. Returns 0 on success.
int am_sound_open(am_sound *sound, const char *device, int latency);
/// Writes to the output, waiting while it is full. Returns 0 on success.
int am_sound_write(am_sound *sound, const int16_t *samples, int count);
void am_sound_free(am_sound *sound);
#endif
