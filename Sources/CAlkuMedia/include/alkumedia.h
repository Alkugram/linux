// AlkuGram for Linux's media decoders: FFmpeg for GIFs, videos, video stickers and voice; rlottie for animated
// stickers (.tgs); PulseAudio for sound. Pictures come out as premultiplied BGRA, rows of width * 4 bytes.
#ifndef ALKUMEDIA_H
#define ALKUMEDIA_H
#include <stdint.h>

// MARK: - Video frames

typedef struct am_decoder am_decoder;
/// Opens a file's video stream; NULL when it has none or cannot be read.
am_decoder *am_decoder_open(const char *path);
/// The picture's size, the length in seconds (0 when unknown) and the frame rate (0 when unknown).
void am_decoder_info(const am_decoder *decoder, int *width, int *height, double *duration, double *fps);
/// Decodes the next frame scaled to width × height into `out`. Returns the frame's time in seconds, or -1 at the end
/// of the file or on an error.
double am_decoder_next(am_decoder *decoder, int width, int height, uint8_t *out);
/// Goes to the frame at or before `seconds`; the next frames decoded are from there (frames before `seconds` are
/// skipped). Returns 0 on success.
int am_decoder_seek(am_decoder *decoder, double seconds);
/// Leaves out the frames before `seconds`, decoding on from here (playback that fell behind its clock).
void am_decoder_skip(am_decoder *decoder, double seconds);
void am_decoder_close(am_decoder *decoder);

/// Bytes that come from elsewhere than a finished file: a video that is still being downloaded.
typedef struct {
    void *context;
    int64_t size;
    /// Up to `count` bytes from `offset`; waits until there are some. 0 at the end, -1 when it is given up. Called on the
    /// decoder's or player's own thread.
    int (*read)(void *context, int64_t offset, uint8_t *out, int count);
    /// Nobody reads any more.
    void (*release)(void *context);
    /// The bytes can only be read in their order: a piece of a fragmented MP4, put together from its beginning and the
    /// fragments from some moment on. Seeking then means opening another piece.
    int forward;
} am_source;
/// These wait for the first bytes, so not on the main thread. The source is released with the decoder, or at once when
/// nothing can be read.
am_decoder *am_decoder_open_source(am_source source);

// MARK: - Files to send

typedef struct {
    /// The picture's or video's size as shown (a phone's turned video: turned back); 0 without one.
    int width, height;
    double duration;
    /// A video or picture stream that is not a song's cover; the number of its frames when known (0: unknown).
    int has_video;
    int has_audio;
    /// A cover picture attached to a song.
    int has_cover;
    char title[256], performer[256];
} am_file_info;
/// Reads what a media file says about itself. Returns 0, or -1 when FFmpeg cannot read it.
int am_probe(const char *path, am_file_info *info);
/// A picture file, a video's first frame or a song's cover, turned as it is shown and scaled down to fit box × box
/// (never up). `turned` (may be NULL) tells whether it had to be turned. Free the pixels with am_free. NULL when there
/// is none.
uint8_t *am_picture(const char *path, int box, int *width, int *height, int *turned);
void am_free(void *pointer);
/// Writes a JPEG (what is transparent becomes white); quality 1 to 100. Returns 0 on success.
int am_write_jpeg(const char *path, const uint8_t *bgra, int width, int height, int quality);
/// Writes a WebP with its transparency from premultiplied BGRA; quality 1 to 100. Returns 0 on success, -2 when this
/// system's FFmpeg has no WebP encoder.
int am_write_webp(const char *path, const uint8_t *bgra, int width, int height, int quality);

// MARK: - Editing a video

/// Quarter turns clockwise a decoded picture needs to stand upright (a phone's turned video), 0 to 3.
int am_decoder_turns(const am_decoder *decoder);

/// How a decoded picture becomes the edited one: coloured, turned and mirrored, cropped, drawn over.
typedef struct {
    /// Quarter turns clockwise, then mirrored left to right.
    int turns, mirrored;
    /// The kept part of the turned picture, and the size of the result (no scaling here).
    int x, y, width, height;
    /// 33 × 33 × 33 colours (blue fastest, then green, then red), each three 8.8 fixed-point values blue, green, red;
    /// NULL: as they are.
    const uint16_t *colors;
    /// Darker towards the corners of the whole picture, 0 to 1.
    double vignette;
    /// Premultiplied BGRA of the result's size laid over it, or NULL.
    const uint8_t *overlay;
    /// Opaque BGRA of the result's size, seen where the kept part reaches outside the picture (a story's backdrop); NULL:
    /// the picture's edge goes on.
    const uint8_t *under;
} am_compose_plan;
#define AM_COLORS 33
/// `source` is BGRA of w × h, `out` of plan->width × plan->height.
void am_compose(const uint8_t *source, int w, int h, const am_compose_plan *plan, uint8_t *out);

typedef struct {
    double start, end;
    /// The size the file's own pictures are decoded at, before the plan.
    int decodeWidth, decodeHeight;
    am_compose_plan plan;
    int mute;
    int videoRate, audioRate, audioChannels;
    /// The pictures are taken over as they are (only the sound is dropped); start, end and plan are not used.
    int copy;
    /// Seconds between key pictures; 0: every 60 pictures.
    int keyframes;
    /// Another file's sound over its own, from `soundStart` on; NULL: its own alone. `mute` silences only its own.
    const char *sound;
    double soundStart;
    /// The file is a picture, seen from 0 to `end`.
    int still;
    /// With `sound`: how loud that and the file's own are, 1 as they are; an `ownVolume` of 0 leaves the own one out.
    double soundVolume, ownVolume;
    /// Written as a fragment for each key picture, as the qualities of a channel's video are.
    int fragmented;
} am_edit;
/// Writes the edited video as an MP4 (H.264, AAC). `progress` gets 0 to 1 and answers non-zero to stop. Returns 0 on
/// success; the file is removed otherwise. Takes long: not on the main thread.
int am_edit_video(const char *in, const char *out, const am_edit *edit, int (*progress)(void *user, double done), void *user);

// MARK: - Lottie (.tgs)

typedef struct am_lottie am_lottie;
/// Opens a gzipped (.tgs) or plain Lottie JSON file.
am_lottie *am_lottie_open(const char *path);
void am_lottie_info(const am_lottie *lottie, int *width, int *height, int *frames, double *fps);
void am_lottie_render(am_lottie *lottie, int frame, int width, int height, uint8_t *out);
void am_lottie_close(am_lottie *lottie);

/// Reads a gzipped or plain file whole (a .tgv wallpaper pattern) into memory the caller frees; NULL on failure or
/// past 32 MB. `size` gets its length without the zero byte after it.
char *am_gunzip_file(const char *path, int *size);

/// Writes a JPEG of width * height BGRA pixels (alpha is ignored). Returns 0 on success.
int am_jpeg_write(const char *path, const uint8_t *bgra, int width, int height);

// MARK: - Sound

typedef struct am_player am_player;
/// Opens a file's audio stream for playback (paused); NULL when it has none.
am_player *am_player_open(const char *path);
/// Sound from a source, played from `start` on; `duration` counts when the source does not say its own.
am_player *am_player_open_source(am_source source, double start, double duration);
void am_player_play(am_player *player);
void am_player_pause(am_player *player);
void am_player_seek(am_player *player, double seconds);
/// Leaves out the sound before `seconds`, reading on from where it is (a piece that is opened a little late).
void am_player_skip(am_player *player, double seconds);
/// The playback speed, 0.2 to 2.5; the pitch stays.
void am_player_set_rate(am_player *player, double rate);
/// The loudness, 0 to 1 (up to 1.3: louder than the file), of what is played from now on.
void am_player_set_volume(am_player *player, double volume);
/// What is heard now, in seconds.
double am_player_position(am_player *player);
double am_player_duration(am_player *player);
/// 0 paused, 1 playing, 2 played to the end.
int am_player_state(am_player *player);
/// Keeps the sound as it is decoded (before the volume and the speed), for who draws it.
void am_player_tap(am_player *player, int on);
/// Takes up to `max` of the samples kept: mono, 48000 a second, from `time` seconds into the file; `fresh`: 1 when they do
/// not go on from the last ones taken (a seek).
int am_player_tapped(am_player *player, int16_t *out, int max, double *time, int *fresh);
/// 1 while sound goes to PulseAudio/PipeWire, 0 when there is no sound server (the clock still runs).
int am_player_has_output(am_player *player);
/// Returns at once, even while the sound server hangs.
void am_player_close(am_player *player);

/// The speed change itself: interleaved 16-bit stereo at 48 kHz in, the same sound shorter or longer out.
typedef struct am_stretch am_stretch;
am_stretch *am_stretch_create(void);
void am_stretch_free(am_stretch *stretch);
void am_stretch_reset(am_stretch *stretch);
void am_stretch_set_rate(am_stretch *stretch, double rate);
/// Input frames taken in but not heard in the output yet.
int64_t am_stretch_pending(const am_stretch *stretch);
/// Room `process` may need for `samples` more input frames, in frames.
int64_t am_stretch_bound(const am_stretch *stretch, int samples);
/// Takes `samples` frames and writes what is ready to `out`; returns the frames written. `last` empties it.
int am_stretch_process(am_stretch *stretch, const int16_t *data, int samples, int last, int16_t *out);

#endif
