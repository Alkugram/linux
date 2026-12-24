// swscale and tight buffers (not public). On x86 a 4:2:0 picture (most photos and videos) turned to BGRA in its own size is
// written in whole vectors, up to 32 bytes past the last pixel of a row (widths such as 40 or 200), whatever the stride
// says; into a width × height × 4 buffer that is past its end. ARM's code does not, so it shows only on x86. Every BGRA picture therefore goes through a buffer with room after each row.
#ifndef ALKU_SCALE_H
#define ALKU_SCALE_H

#include <libavutil/mem.h>
#include <libswscale/swscale.h>
#include <stdint.h>
#include <string.h>

static inline size_t roomy_stride(int width) { return (((size_t)width * 4 + 63) & ~(size_t)63) + 64; }

/// Scales into `out`, width × height × 4 bytes without any padding. Returns 0, or -1 when nothing was scaled.
static inline int scale_to_bgra(struct SwsContext *sws, const uint8_t *const *data, const int *linesize, int rows, uint8_t *out, int width, int height) {
    size_t stride = roomy_stride(width), row = (size_t)width * 4;
    uint8_t *roomy = av_malloc(stride * (size_t)height);
    if (!roomy) return -1;
    uint8_t *planes[4] = { roomy };
    int strides[4] = { (int)stride };
    int done = sws_scale(sws, data, linesize, 0, rows, planes, strides);
    if (done > 0) for (int y = 0; y < height; y++) memcpy(out + (size_t)y * row, roomy + (size_t)y * stride, row);
    av_free(roomy);
    return done > 0 ? 0 : -1;
}

/// Scales from `bgra`, width × height × 4 bytes without any padding, into a frame's planes. Returns 0 or -1.
static inline int scale_from_bgra(struct SwsContext *sws, const uint8_t *bgra, int width, int height, uint8_t *const *data, const int *linesize) {
    size_t stride = roomy_stride(width), row = (size_t)width * 4;
    uint8_t *roomy = av_mallocz(stride * (size_t)height);
    if (!roomy) return -1;
    for (int y = 0; y < height; y++) memcpy(roomy + (size_t)y * stride, bgra + (size_t)y * row, row);
    const uint8_t *planes[4] = { roomy };
    int strides[4] = { (int)stride };
    int done = sws_scale(sws, planes, strides, 0, height, data, linesize);
    av_free(roomy);
    return done > 0 ? 0 : -1;
}

#endif
