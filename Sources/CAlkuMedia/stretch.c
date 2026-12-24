// Playback speed without a change of pitch (WSOLA): 30 ms pieces of the sound, taken from the input `rate` times
// faster than they are laid out, each moved by up to 8 ms to where it best continues the piece before it, and
// crossfaded over half their length. Interleaved 16-bit stereo at 48 kHz.
#include "alkumedia.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { HOP = 720, SEARCH = 384, STEP = 4 };

struct am_stretch {
    int16_t *input;      // frames not used up yet
    int64_t frames, capacity;
    double at;           // where the next piece is wanted, in `input`
    int64_t follows;     // where the piece before goes on, in `input`
    int started;
    double rate;
};

am_stretch *am_stretch_create(void) {
    am_stretch *s = calloc(1, sizeof(am_stretch));
    if (s) s->rate = 1;
    return s;
}

void am_stretch_free(am_stretch *s) {
    if (!s) return;
    free(s->input);
    free(s);
}

void am_stretch_reset(am_stretch *s) {
    s->frames = 0;
    s->at = 0;
    s->follows = 0;
    s->started = 0;
}

void am_stretch_set_rate(am_stretch *s, double rate) { s->rate = rate < 0.2 ? 0.2 : rate > 2.5 ? 2.5 : rate; }

int64_t am_stretch_pending(const am_stretch *s) { return s->frames - (s->started ? s->follows : 0); }

int64_t am_stretch_bound(const am_stretch *s, int samples) {
    return (int64_t)((s->frames + samples) / s->rate) + s->frames + samples + 4 * HOP;
}

/// The start within SEARCH of `want` that looks most like the sound at `follows`.
static int64_t best(const am_stretch *s, int64_t want) {
    const int16_t *a = s->input + s->follows * 2;
    int64_t from = want - SEARCH < 0 ? 0 : want - SEARCH, found = want;
    double top = -1e30;
    for (int64_t c = from; c <= want + SEARCH; c += STEP) {
        const int16_t *b = s->input + c * 2;
        double dot = 0, energy = 1;
        for (int i = 0; i < HOP; i += STEP) {
            double x = a[i * 2] + a[i * 2 + 1], y = b[i * 2] + b[i * 2 + 1];
            dot += x * y;
            energy += y * y;
        }
        double score = dot / sqrt(energy);
        if (score > top) { top = score; found = c; }
    }
    return found;
}

static void drop(am_stretch *s, int64_t n) {
    if (n <= 0) return;
    if (n > s->frames) n = s->frames;
    memmove(s->input, s->input + n * 2, (size_t)(s->frames - n) * 4);
    s->frames -= n;
    s->at -= n;
    s->follows -= n;
}

int am_stretch_process(am_stretch *s, const int16_t *data, int samples, int last, int16_t *out) {
    if (s->frames + samples > s->capacity) {
        int64_t capacity = (s->frames + samples) * 2;
        int16_t *grown = realloc(s->input, (size_t)capacity * 4);
        if (!grown) return 0;
        s->input = grown;
        s->capacity = capacity;
    }
    if (samples > 0) memcpy(s->input + s->frames * 2, data, (size_t)samples * 4);
    s->frames += samples;
    int64_t made = 0;
    if (s->rate != 1) {
        while (1) {
            if (!s->started) {
                if (s->frames < HOP) break;
                memcpy(out + made * 2, s->input, HOP * 4);
                made += HOP;
                s->started = 1;
                s->follows = HOP;
                s->at = HOP * s->rate;
            }
            int64_t want = (int64_t)s->at;
            if (want + SEARCH + 2 * HOP > s->frames || s->follows + HOP > s->frames) break;
            int64_t start = best(s, want);
            const int16_t *a = s->input + s->follows * 2, *b = s->input + start * 2;
            for (int i = 0; i < HOP; i++) {
                float f = (float)(i + 1) / (HOP + 1);
                for (int c = 0; c < 2; c++) out[(made + i) * 2 + c] = (int16_t)lrintf(a[i * 2 + c] * (1 - f) + b[i * 2 + c] * f);
            }
            made += HOP;
            s->follows = start + HOP;
            s->at += HOP * s->rate;
            int64_t keep = (int64_t)s->at - SEARCH;
            drop(s, keep < s->follows ? keep : s->follows);
        }
    }
    if (s->rate == 1 || last) {
        // Back to the sound as it is, from where the last piece goes on.
        int64_t from = s->started ? s->follows : 0;
        int64_t n = s->frames - from;
        if (n > 0) { memcpy(out + made * 2, s->input + from * 2, (size_t)n * 4); made += n; }
        am_stretch_reset(s);
    }
    return (int)made;
}
