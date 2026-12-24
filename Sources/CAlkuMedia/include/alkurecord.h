// AlkuGram for Linux's recording: the microphone (PulseAudio or PipeWire's Pulse server), the camera (V4L2) and the
// encoders of voice messages (Opus in OGG) and round video messages (H.264 and AAC in MP4), all through libraries the
// app already uses. Sound is 16-bit mono at 48 kHz, pictures are square BGRA.
#ifndef ALKURECORD_H
#define ALKURECORD_H
#include <stdint.h>

#define AM_RECORD_RATE 48000

// MARK: - Microphone

typedef struct am_mic am_mic;
/// Sound as it comes, on the microphone's own thread.
typedef void (*am_mic_samples)(void *user, const int16_t *samples, int count);
/// 1: the microphone is open; -1: it cannot be opened or went away (`message` says why). On the same thread.
typedef void (*am_mic_state)(void *user, int state, const char *message);
/// Starts recording from a source (NULL or "": the default one). Returns at once; NULL only when out of memory.
am_mic *am_mic_open(const char *source, am_mic_samples samples, am_mic_state state, void *user);
/// Releases the microphone. No callback runs once this has returned. Not from a callback.
void am_mic_close(am_mic *mic);

// MARK: - Voice messages

/// Encodes `count` samples from sample `first` of a file of raw samples (`offset` bytes into it) as Opus in OGG.
/// 0 on success; a negative number leaves no file.
int am_voice_encode(const char *pcm, int64_t offset, int64_t first, int64_t count, const char *out);

// MARK: - Camera

typedef struct am_camera am_camera;
/// The first capture device's path into `out`; 0 when there is one.
int am_camera_find(char *out, int size);
/// Opens a camera and starts it; NULL when it cannot be used (`error`, when given, gets why).
am_camera *am_camera_open(const char *device, char *error, int errorSize);
/// The next picture, its middle square scaled to side × side BGRA. 1: written; 0: none within `timeout` milliseconds;
/// -1: the camera is gone.
int am_camera_read(am_camera *camera, int timeout, int side, uint8_t *out);
/// The same for a photo: opened with the size nearest to width × height, whole pictures of the size it answered with.
am_camera *am_camera_open_photo(const char *device, int width, int height, char *error, int errorSize);
void am_camera_size(const am_camera *camera, int *width, int *height);
int am_camera_read_photo(am_camera *camera, int timeout, int width, int height, uint8_t *out);
void am_camera_close(am_camera *camera);

// MARK: - Pictures kept while recording

typedef struct am_packer am_packer;
/// Packs and unpacks side × side BGRA pictures as JPEG. One thread at a time.
am_packer *am_packer_create(int side);
/// The packed size, or a negative number; the bytes stay valid until the next call.
int am_packer_pack(am_packer *packer, const uint8_t *bgra, const uint8_t **data);
int am_packer_unpack(am_packer *packer, const uint8_t *data, int size, uint8_t *bgra);
void am_packer_free(am_packer *packer);

// MARK: - Round video messages

typedef struct am_round am_round;
/// Bit rates in bits a second; without an audio rate the file has no sound track (a video photo).
am_round *am_round_create(const char *path, int side, int videoRate, int audioRate);
/// Pictures and sound in order of time, each from 0; both may be ahead of the other.
int am_round_picture(am_round *round, const uint8_t *bgra, double seconds);
int am_round_sound(am_round *round, const int16_t *samples, int count);
/// Ends the file and frees everything. 0: the file is whole; otherwise it is removed.
int am_round_finish(am_round *round);

#endif
