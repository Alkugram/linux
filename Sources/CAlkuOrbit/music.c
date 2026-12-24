#include "alkuorbit.h"
#include <complex.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { HALF = AO_FRAME / 2 };

struct ao_features {
    double rate, start;
    int bass_low, bass_high, top, held;
    float window[AO_FRAME], previous[HALF], pending[AO_FRAME];
    float complex turn[HALF], work[AO_FRAME];
};

ao_features *ao_features_create(double rate) {
    if (!(rate > 0)) return NULL;
    ao_features *f = calloc(1, sizeof *f);
    if (!f) return NULL;
    f->rate = rate;
    double bin = rate / AO_FRAME;
    f->bass_low = (int)fmax((int)(30 / bin), 1);
    f->bass_high = (int)fmax((int)(160 / bin), 2);
    f->top = (int)fmin((int)(9000 / bin), HALF - 1);
    // vDSP's Hann window with vDSP_HANN_NORM.
    for (int i = 0; i < AO_FRAME; i++) f->window[i] = (float)(0.816496580927726 * (1 - cos(2 * M_PI * i / AO_FRAME)));
    for (int i = 0; i < HALF; i++) f->turn[i] = cexpf(-2 * (float)M_PI * I * i / AO_FRAME);
    return f;
}

void ao_features_free(ao_features *f) { free(f); }

void ao_features_reset(ao_features *f, double time) {
    f->held = 0;
    f->start = time;
    memset(f->previous, 0, sizeof f->previous);
}

static ao_frame process(ao_features *f) {
    for (int i = 0, j = 0; i < AO_FRAME; i++) {
        f->work[j] = f->pending[i] * f->window[i];
        int bit = AO_FRAME >> 1;
        for (; bit && (j & bit); bit >>= 1) j ^= bit;
        j |= bit;
    }
    for (int len = 2; len <= AO_FRAME; len <<= 1) {
        int step = AO_FRAME / len, half = len / 2;
        for (int i = 0; i < AO_FRAME; i += len) for (int k = 0; k < half; k++) {
            float complex a = f->work[i + k], b = f->work[i + k + half], w = f->turn[k * step];
            // By hand: C's complex product checks for infinities.
            float complex t = (crealf(b) * crealf(w) - cimagf(b) * cimagf(w)) + I * (crealf(b) * cimagf(w) + cimagf(b) * crealf(w));
            f->work[i + k] = a + t;
            f->work[i + k + half] = a - t;
        }
    }
    float low = 0, all = 0, rise = 0;
    for (int k = 1; k <= f->top; k++) {
        // vDSP_fft_zrip gives twice the transform.
        float re = 2 * crealf(f->work[k]), im = 2 * cimagf(f->work[k]), power = re * re + im * im, l = log1pf(sqrtf(power));
        all += power;
        if (k >= f->bass_low && k <= f->bass_high) low += power;
        rise += fmaxf(0, l - f->previous[k]);
        f->previous[k] = l;
    }
    return (ao_frame){ f->start, 10 * log10f(low + 1e-6f), 10 * log10f(all + 1e-6f), rise };
}

int ao_features_append(ao_features *f, const int16_t *samples, int count, ao_frame *out, int max) {
    int made = 0;
    while (count > 0) {
        int n = AO_FRAME - f->held;
        if (n > count) n = count;
        for (int i = 0; i < n; i++) f->pending[f->held + i] = samples[i] / 32768.0f;
        f->held += n; samples += n; count -= n;
        if (f->held < AO_FRAME) break;
        ao_frame frame = process(f);
        if (made < max) out[made++] = frame;
        memmove(f->pending, f->pending + AO_HOP, (AO_FRAME - AO_HOP) * sizeof(float));
        f->held = AO_FRAME - AO_HOP;
        f->start += AO_HOP / f->rate;
    }
    return made;
}

int ao_tempo_lag(const float *onset, int count, double rate) {
    double best = 0;
    int found = 0, lo = (int)(60 * rate / 180), hi = (int)(60 * rate / 70);
    for (int lag = lo; lag <= hi && lag < count && lo < hi; lag++) {
        double sum = 0, away = log2(60 * rate / lag / 120), weight = exp(-0.5 * away * away);
        for (int i = 0; i < count - lag; i++) sum += (double)(onset[i] * onset[i + lag]);
        if (sum * weight > best) { best = sum * weight; found = lag; }
    }
    return found;
}

static float at(const float *onset, int count, double x) {
    int i = (int)floor(x);
    if (i < 0 || i + 1 >= count) return 0;
    float f = (float)(x - i);
    return onset[i] * (1 - f) + onset[i + 1] * f;
}

void ao_comb_fit(const float *onset, int count, int lag, double *period, double *phase) {
    double score = -1;
    *period = lag; *phase = 0;
    for (double p = lag - 1.0; p <= lag + 1.0; p += 0.01) for (double phi = 0; phi < p; phi += 0.5) {
        double s = 0;
        for (double x = phi; x < count - 1; x += p) s += at(onset, count, x);
        if (s > score) { score = s; *period = p; *phase = phi; }
    }
}
