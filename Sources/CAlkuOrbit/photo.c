#include "alkuorbit.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

int ao_photo_blur_height(int height) { return height + (int)ceil(height * 0.14); }

/// A gradient of four stops.
static float stops(const float *at, const float *value, float t) {
    if (t <= at[0]) return value[0];
    for (int i = 1; i < 4; i++) if (t <= at[i]) return value[i - 1] + (value[i] - value[i - 1]) * (t - at[i - 1]) / (at[i] - at[i - 1]);
    return value[3];
}
static float whole(float t) { return stops((const float[]){0, 0.71f, 0.90f, 1}, (const float[]){1, 1, 0.7f, 0}, t); }
static float sharp(float t) { return stops((const float[]){0, 0.66f, 0.94f, 1}, (const float[]){1, 1, 0, 0}, t); }

static float linear(float v) { return v <= 0.04045f ? v / 12.92f : powf((v + 0.055f) / 1.055f, 2.4f); }
static float encoded(float v) { return v <= 0.0031308f ? v * 12.92f : 1.055f * powf(v, 1 / 2.4f) - 0.055f; }

void ao_photo_blur(const uint8_t *in, int width, int height, uint8_t *out) {
    const int w = width * 2, h = ao_photo_blur_height(height), left = width / 2;
    const double sigma = width / 24.0;
    const int radius = (int)fmax(1, ceil(sigma * 3));
    float *a = malloc(sizeof(float) * 3 * w * h), *b = malloc(sizeof(float) * 3 * w * h), *kernel = malloc(sizeof(float) * (2 * radius + 1));
    if (!a || !b || !kernel) { free(a); free(b); free(kernel); memset(out, 0, (size_t)w * h * 4); return; }
    float table[256], total = 0;
    for (int i = 0; i < 256; i++) table[i] = linear(i / 255.0f);
    for (int i = -radius; i <= radius; i++) total += kernel[i + radius] = (float)exp(-(double)i * i / (2 * sigma * sigma));
    for (int i = 0; i <= 2 * radius; i++) kernel[i] /= total;
    for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
        const int sx = x < left ? 0 : x >= left + width ? width - 1 : x - left, sy = y < height ? y : height - 1;
        const uint8_t *p = in + (sy * width + sx) * 4;
        for (int c = 0; c < 3; c++) a[(y * w + x) * 3 + c] = table[p[c]];
    }
    for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
        float s[3] = {0, 0, 0};
        for (int i = -radius; i <= radius; i++) {
            const int at = x + i < 0 ? 0 : x + i >= w ? w - 1 : x + i;
            const float *p = a + (y * w + at) * 3, k = kernel[i + radius];
            s[0] += p[0] * k; s[1] += p[1] * k; s[2] += p[2] * k;
        }
        memcpy(b + (y * w + x) * 3, s, sizeof s);
    }
    uint8_t code[4097];
    for (int i = 0; i <= 4096; i++) code[i] = (uint8_t)lrintf(encoded(i / 4096.0f) * 255);
    for (int y = 0; y < h; y++) {
        float *row = a;
        memset(row, 0, sizeof(float) * 3 * w);
        for (int i = -radius; i <= radius; i++) {
            const int at = y + i < 0 ? 0 : y + i >= h ? h - 1 : y + i;
            const float *p = b + at * w * 3, k = kernel[i + radius];
            for (int x = 0; x < w * 3; x++) row[x] += p[x] * k;
        }
        const float alpha = whole((y + 0.5f) / h);
        for (int x = 0; x < w; x++) {
            uint8_t *o = out + (y * w + x) * 4;
            for (int c = 0; c < 3; c++) { const float v = row[x * 3 + c]; o[c] = (uint8_t)(code[v <= 0 ? 0 : v >= 1 ? 4096 : (int)(v * 4096)] * alpha + 0.5f); }
            o[3] = (uint8_t)(255 * alpha + 0.5f);
        }
    }
    free(a); free(b); free(kernel);
}

void ao_photo_fade(uint8_t *p, int width, int height) {
    for (int y = 0; y < height; y++) {
        const float t = (y + 0.5f) / height, alpha = sharp(t) * whole(t / 1.14f);
        if (alpha >= 1) continue;
        for (int i = y * width * 4; i < (y + 1) * width * 4; i++) p[i] = (uint8_t)(p[i] * alpha + 0.5f);
    }
}
