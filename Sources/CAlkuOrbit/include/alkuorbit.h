// The profile header's pictures and sums that are too heavy for Swift: the glass drops and their light (the Mac's
// ProfileGiftDrop.metal and ProfileClubLight.metal, drawn here by the CPU) and the music's features and tempo (its
// AudioFeatureExtractor and ProfileBeatMath). Pictures are premultiplied BGRA, rows of width * 4 bytes.
#pragma once
#include <stdint.h>

/// ProfileGiftDropParams: lengths in points, `center` in the picture, `scale` pixels per point.
typedef struct {
    float center[2], radius, scale;
    float time, flow, wobble, dim;
    float pull[2], squash[2];
    float tint[3], fill, glow;
} ao_drop;

/// The drop under its sticker (`body`) and over it (`front`). `stars`: eight numbers a star (ProfileGiftSparkles.packed);
/// `symbol`: the 118 x 64 alpha atlas of the gift's symbol, or NULL.
void ao_drop_render(const ao_drop *drop, const float *stars, int count, const uint8_t *symbol, int width, int height, uint8_t *body, uint8_t *front);

/// The atlas from a square picture's alpha: 64, 32 and 16 pixels, 2 apart.
void ao_symbol_atlas(const uint8_t *bgra, int side, uint8_t *atlas);

/// The drops' light on the photo's edge (profileGiftLightFragment): the photo's circle of `radius` points in the middle of
/// a square picture; seven numbers a drop: x, y, radius, r, g, b, strength.
void ao_rim_render(float radius, float scale, int side, const float *drops, int count, uint8_t *out);

/// The night over the page's backdrop (profileClubFragment).
typedef struct { float avatar[2], radius, night, beat, bass, scale; float fallback[3]; } ao_club;
void ao_club_render(const ao_club *club, const float *drops, int count, int width, int height, uint8_t *out);

// MARK: - Music

enum { AO_FRAME = 2048, AO_HOP = 512 };
typedef struct { double time; float bass_db, level_db, flux; } ao_frame;
typedef struct ao_features ao_features;
ao_features *ao_features_create(double sample_rate);
void ao_features_free(ao_features *features);
/// Starts over at `time` seconds into the stream.
void ao_features_reset(ao_features *features, double time);
/// Mono samples continuing the stream; writes the frames they complete (at most `max`) and answers how many.
int ao_features_append(ao_features *features, const int16_t *samples, int count, ao_frame *out, int max);

/// ProfileBeatMath.tempoLag (0: none) and combFit.
int ao_tempo_lag(const float *onset, int count, double rate);
void ao_comb_fit(const float *onset, int count, int lag, double *period, double *phase);

// MARK: - The photo opened to the page's width

/// expandedPhotoBlur: a photo (premultiplied BGRA) with its edges stretched to twice its width and 1.14 of its height, blurred
/// in linear light, fading out at the bottom (expandedPhotoFade). `out`: width * 2 by ao_photo_blur_height(height) pixels.
int ao_photo_blur_height(int height);
void ao_photo_blur(const uint8_t *bgra, int width, int height, uint8_t *out);
/// expandedPhotoFade(sharp: true) over the photo itself, inside the fade of the whole.
void ao_photo_fade(uint8_t *bgra, int width, int height);
