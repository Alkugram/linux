#include "alkuorbit.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

typedef struct { float x, y; } v2;

static inline float clampf(float v, float lo, float hi) { return v < lo ? lo : v > hi ? hi : v; }
static inline float sat(float v) { return clampf(v, 0, 1); }
static inline float mix(float a, float b, float t) { return a + (b - a) * t; }
static inline float smooth(float a, float b, float x) { float t = sat((x - a) / (b - a)); return t * t * (3 - 2 * t); }
static inline float fract(float v) { return v - floorf(v); }
static inline float max3(const float *c) { return fmaxf(c[0], fmaxf(c[1], c[2])); }
static inline uint8_t byte(float v) { return (uint8_t)(sat(v) * 255 + 0.5f); }

static float hash(float x, float y) {
    x = fract(x * 123.34f);
    y = fract(y * 456.21f);
    float d = x * (x + 45.32f) + y * (y + 45.32f);
    return fract((x + d) * (y + d));
}

static float noise(float x, float y) {
    float ix = floorf(x), iy = floorf(y), fx = x - ix, fy = y - iy;
    float ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy);
    return mix(mix(hash(ix, iy), hash(ix + 1, iy), ux), mix(hash(ix, iy + 1), hash(ix + 1, iy + 1), ux), uy);
}

static float fbm(float x, float y) {
    float sum = 0, amp = 0.5f;
    for (int k = 0; k < 3; k++) {
        sum += amp * noise(x, y);
        // The shader's float2x2 is given by columns.
        float nx = 1.6f * x - 1.2f * y + 1.7f, ny = 1.2f * x + 1.6f * y + 9.2f;
        x = nx; y = ny;
        amp *= 0.5f;
    }
    return sum;
}

/// The haze is soft: it is worked out on a grid over the drop and read between its points.
enum { GRID = 40 };
#define GRID_REACH 1.2f
typedef struct { float cloud[GRID * GRID], warp[GRID * GRID]; } haze;

static void make_haze(haze *h, float flow, int side) {
    float drift = flow * 0.35f;
    for (int j = 0; j < side; j++) for (int i = 0; i < side; i++) {
        float x = ((float)i / (side - 1) * 2 - 1) * GRID_REACH, y = ((float)j / (side - 1) * 2 - 1) * GRID_REACH;
        if (x * x + y * y > 1.7f) { h->cloud[j * side + i] = h->warp[j * side + i] = 0; continue; }
        float wx = fbm(x * 1.7f, y * 1.7f + drift), wy = fbm(x * 1.7f + 5.2f, y * 1.7f - drift);
        h->cloud[j * side + i] = smooth(0.35f, 0.80f, fbm(x * 2.2f + wx * 1.5f - drift * 0.6f, y * 2.2f + wy * 1.5f - drift * 0.6f));
        h->warp[j * side + i] = wy;
    }
}

static void read_haze(const haze *h, int side, float x, float y, float *cloud, float *warp) {
    float gx = clampf((x / GRID_REACH + 1) * 0.5f * (side - 1), 0, side - 1.001f), gy = clampf((y / GRID_REACH + 1) * 0.5f * (side - 1), 0, side - 1.001f);
    int i = (int)gx, j = (int)gy, at = j * side + i;
    float fx = gx - i, fy = gy - j;
    *cloud = mix(mix(h->cloud[at], h->cloud[at + 1], fx), mix(h->cloud[at + side], h->cloud[at + side + 1], fx), fy);
    *warp = mix(mix(h->warp[at], h->warp[at + 1], fx), mix(h->warp[at + side], h->warp[at + side + 1], fx), fy);
}

static float atlas_at(const uint8_t *atlas, float x, float y) {
    // As a sampler reads: texels at half coordinates.
    x = clampf(x - 0.5f, 0, 116.999f); y = clampf(y - 0.5f, 0, 62.999f);
    int i = (int)x, j = (int)y;
    float fx = x - i, fy = y - j;
    const uint8_t *a = atlas + j * 118 + i;
    return mix(mix(a[0], a[1], fx), mix(a[118], a[119], fx), fy) / 255;
}

static void stars_at(float ex, float ey, const float *data, int count, const uint8_t *atlas, const float *tint, float scale, int layer, float out[4]) {
    out[0] = out[1] = out[2] = out[3] = 0;
    for (int i = 0; i + 7 < count; i += 8) {
        const float *s = data + i;
        if ((s[7] > 0.5f) != layer) continue;
        float size = s[2], dx = ex - s[0], dy = ey - s[1], reach = size * 1.3f;
        if (fabsf(dx) > reach || fabsf(dy) > reach) continue;
        float h = sat(1 - sqrtf(dx * dx + dy * dy) / reach), halo = s[6] * h * h;
        float lx = (s[3] * dx + s[4] * dy) / size + 0.5f, ly = (-s[4] * dx + s[3] * dy) / size + 0.5f, icon = 0;
        if (atlas && lx > 0 && ly > 0 && lx < 1 && ly < 1) {
            float px = size * scale, level = px > 32 ? 64 : px > 16 ? 32 : 16, left = px > 32 ? 0 : px > 16 ? 66 : 100;
            icon = atlas_at(atlas, left + 0.5f + lx * (level - 1), 0.5f + ly * (level - 1)) * s[5];
        }
        float alpha = icon + halo * (1 - icon);
        for (int c = 0; c < 3; c++) out[c] = icon + tint[c] * halo * (1 - icon) + out[c] * (1 - alpha);
        out[3] = alpha + out[3] * (1 - alpha);
    }
}

void ao_drop_render(const ao_drop *p, const float *stars, int count, const uint8_t *symbol, int width, int height, uint8_t *body, uint8_t *front) {
    memset(body, 0, (size_t)width * height * 4);
    memset(front, 0, (size_t)width * height * 4);
    const float R = p->radius, scale = p->scale, *tint = p->tint, fill = p->fill, glow = p->glow, dim = p->dim, time = p->time;
    if (R <= 0 || scale <= 0) return;
    int grid = (int)clampf(R * scale, 16, GRID);
    haze field;
    make_haze(&field, p->flow, grid);

    float pull = sqrtf(p->pull[0] * p->pull[0] + p->pull[1] * p->pull[1]);
    v2 way = pull > 0.01f ? (v2){ p->pull[0] / pull, p->pull[1] / pull } : (v2){ 1, 0 }, side = { -way.y, way.x };
    const float st = fminf(pull / R, 0.8f), follow = 0.45f, along = 1 + 0.7f * st, across = 1 + 0.3f * st;
    float dent = sqrtf(p->squash[0] * p->squash[0] + p->squash[1] * p->squash[1]);
    v2 toward = dent > 0.001f ? (v2){ p->squash[0] / dent, p->squash[1] / dent } : (v2){ 0, 0 };
    const float s2 = sinf(0.90f * p->flow), c2 = cosf(0.90f * p->flow), s3 = sinf(1 - 1.30f * p->flow), c3 = cosf(1 - 1.30f * p->flow), s4 = sinf(1.70f * p->flow + 2), c4 = cosf(1.70f * p->flow + 2);
    const float haloWidth = clampf(R * 0.12f, 2, 4.5f), held = sat(fill - 1);
    const float rimWidth = mix(clampf(R * 0.06f, 1.3f, 2.2f), 2, held), llen = sqrtf(0.55f * 0.55f + 0.83f * 0.83f), lx = -0.55f / llen, ly = -0.83f / llen;

    for (int y = 0; y < height; y++) for (int x = 0; x < width; x++) {
        float qx = (x + 0.5f) / scale - p->center[0], qy = (y + 0.5f) / scale - p->center[1];
        // The drop's shape here (`drop`).
        float u = (qx * way.x + qy * way.y - follow * pull) / R, ur = u / along;
        ur -= 0.12f * st * ur * ur;
        float vr = (qx * side.x + qy * side.y) / R * across;
        float px = (ur * way.x + vr * side.x) * R, py = (ur * way.y + vr * side.y) * R;
        float ju = (1 - 0.24f * st * ur) / along, jv = across;
        if (dent > 0.001f) {
            float bump = smooth(0.2f, 1, (px * toward.x + py * toward.y) / R), k = R * dent * 1.6f * bump;
            float ox = px, oy = py;
            px += toward.x * k - ox * dent * 0.25f;
            py += toward.y * k - oy * dent * 0.25f;
        }
        float len = sqrtf(px * px + py * py), nx = len > 1e-3f ? px / len : 0, ny = len > 1e-3f ? py / len : -1;
        float sin2 = 2 * nx * ny, cos2 = nx * nx - ny * ny, sin3 = sin2 * nx + cos2 * ny, cos3 = cos2 * nx - sin2 * ny, sin4 = 2 * sin2 * cos2, cos4 = cos2 * cos2 - sin2 * sin2;
        float edge = 1 + p->wobble * (0.050f * (sin2 * c2 + cos2 * s2) + 0.032f * (sin3 * c3 + cos3 * s3) + 0.008f * (sin4 * c4 + cos4 * s4));
        float r = R * edge, gu = (nx * way.x + ny * way.y) * ju, gv = (nx * side.x + ny * side.y) * jv;
        float d = (len - r) / fmaxf(sqrtf(gu * gu + gv * gv), 0.3f), rho = sat(len / r);
        if (d > haloWidth * 5) continue;

        // What fwidth gives for a distance: the change to the pixel at the right and below.
        float aa = fmaxf((fabsf(nx) + fabsf(ny)) / scale, 1e-4f), inside = 1 - smooth(-aa, aa, d);
        float halo = expf(-fmaxf(d, 0) / (haloWidth * (1 + 1.2f * glow))) * (0.18f + 0.18f * glow) * (1 - inside);
        halo *= 1 - smooth(haloWidth * 3, haloWidth * 5, d);
        uint8_t *b = body + ((size_t)y * width + x) * 4, *f = front + ((size_t)y * width + x) * 4;
        if (inside <= 0) {
            for (int c = 0; c < 3; c++) b[2 - c] = byte(tint[c] * halo);
            b[3] = byte(halo);
            continue;
        }
        float cloud, warp, haze[3];
        read_haze(&field, grid, px / R, py / R, &cloud, &warp);
        for (int c = 0; c < 3; c++) haze[c] = mix(tint[c], mix(tint[c], 1, 0.18f), warp);
        float amount = sat(powf(smooth(0.30f, 1, rho), 1.6f) * 0.75f + cloud * (0.30f + 0.45f * rho));

        // The stars float with the gift.
        float ex = qx - p->pull[0] * follow, ey = qy - p->pull[1] * follow, es = (ex * side.x + ey * side.y) * 0.1f * st;
        ex += side.x * es; ey += side.y * es;
        ex *= 0.98f + 0.02f * rho * rho; ey *= 0.98f + 0.02f * rho * rho;
        ex += sinf(py / R * 2.8f + time * 1.1f) * R * 0.01f; ey += cosf(px / R * 2.5f + time * 0.9f) * R * 0.01f;
        const float veil = fminf(amount * 0.45f * fill, 0.7f);

        // The body.
        float a = fminf(amount * 0.9f * fill, 0.95f), alpha = 1 - (1 - a) * (1 - dim), back[4], color[3];
        stars_at(ex, ey, stars, count, symbol, tint, scale, 0, back);
        for (int c = 0; c < 3; c++) {
            color[c] = haze[c] * a * (1 - dim) + haze[c] * glow * (0.07f + 0.11f * (1 - rho * rho));
            color[c] = mix(back[c], haze[c] * back[3], veil) + color[c] * (1 - back[3]);
            color[c] = color[c] * inside + tint[c] * halo;
        }
        alpha = (back[3] + alpha * (1 - back[3])) * inside + halo;
        for (int c = 0; c < 3; c++) b[2 - c] = byte(color[c]);
        b[3] = byte(fmaxf(alpha, max3(color)));

        // The glass over the sticker.
        float over[4];
        stars_at(ex, ey, stars, count, symbol, tint, scale, 1, over);
        float in = fmaxf(-d, 0), dy = py - 1e-4f, dl = sqrtf(px * px + dy * dy), dirx = dl > 0 ? px / dl : 0, diry = dl > 0 ? dy / dl : -1;
        float lit = sat((dirx * lx + diry * ly) * 0.5f + 0.5f);
        lit *= lit;
        float mid = rimWidth * 0.5f;
        float rim = smooth(0, mid, in) * (1 - smooth(mid, mid + rimWidth, in)) * (0.06f + 0.2f * lit) * (1 - 0.35f * held);
        float groove = smooth(rimWidth * 0.5f, rimWidth, in) * (1 - smooth(rimWidth, rimWidth * 2.7f, in));
        float glint = smooth(rimWidth * 0.7f, rimWidth * 1.3f, in) * (1 - smooth(rimWidth * 1.3f, rimWidth * 3, in)) * lit * lit * 0.1f * (1 - 0.6f * held);
        float hx = px + 0.42f * r, hy = py + 0.55f * r, h1 = (hx * 0.8f + hy * 0.6f) / 1.5f, h2 = -hx * 0.6f + hy * 0.8f, hr = clampf(r * 0.1f, 1.8f, mix(5, 3.5f, held));
        float spec = expf(-(h1 * h1 + h2 * h2) / (hr * hr)) * mix(0.22f, 0.14f, held);
        float bx = px - 0.42f * r, by = py - 0.52f * r, br = clampf(r * 0.22f, 3, 10);
        float shine = rim + glint + spec + expf(-(bx * bx + by * by) / (br * br)) * 0.05f + expf(-in / 5) * 0.06f * (1 - 0.5f * held);
        float shade = 0.1f * rho * rho * sat(dirx * 0.45f + diry * 0.89f) + 0.05f * groove * (1 - 0.6f * lit);
        for (int c = 0; c < 3; c++) {
            color[c] = (mix(over[c], haze[c] * over[3], veil) + shine) * (1 - dim);
            color[c] += tint[c] * glow * (0.18f * expf(-rho * rho * 2.5f) + 0.04f) * (1 - 0.7f * over[3]);
        }
        alpha = fmaxf(max3(color), 1 - (1 - over[3]) * (1 - shade));
        for (int c = 0; c < 3; c++) f[2 - c] = byte(color[c] * inside);
        f[3] = byte(alpha * inside);
        // Premultiplied: rounding must not put a colour over its alpha.
        for (int c = 0; c < 3; c++) if (f[c] > f[3]) f[c] = f[3];
    }
}

void ao_symbol_atlas(const uint8_t *bgra, int side, uint8_t *atlas) {
    memset(atlas, 0, 118 * 64);
    const int lefts[3] = { 0, 66, 100 }, sizes[3] = { 64, 32, 16 };
    for (int l = 0; l < 3; l++) for (int y = 0; y < sizes[l]; y++) for (int x = 0; x < sizes[l]; x++) {
        int n = sizes[l], x0 = x * side / n, x1 = (x + 1) * side / n, y0 = y * side / n, y1 = (y + 1) * side / n, sum = 0;
        if (x1 <= x0) x1 = x0 + 1;
        if (y1 <= y0) y1 = y0 + 1;
        for (int j = y0; j < y1; j++) for (int i = x0; i < x1; i++) sum += bgra[(j * side + i) * 4 + 3];
        atlas[y * 118 + lefts[l] + x] = (uint8_t)(sum / ((x1 - x0) * (y1 - y0)));
    }
}

void ao_rim_render(float radius, float scale, int side, const float *drops, int count, uint8_t *out) {
    enum { TURN = 512 };
    float light[TURN + 1][3], wash[TURN + 1][3], center = side / scale / 2;
    // Seen from the photo's middle, the light only depends on the direction.
    for (int k = 0; k <= TURN; k++) {
        float a = (float)k / TURN * 2 * (float)M_PI, nx = cosf(a), ny = sinf(a);
        for (int c = 0; c < 3; c++) light[k][c] = wash[k][c] = 0;
        for (int i = 0; i + 6 < count; i += 7) {
            const float *q = drops + i;
            float tx = q[0] - center, ty = q[1] - center, far = fmaxf(sqrtf(tx * tx + ty * ty), 1), r = q[2];
            float near = expf(-fmaxf(far - radius - r, 0) / 24) * q[6], half = asinf(sat(r / far)) + 0.5f, facing = (nx * tx + ny * ty) / far;
            float l = smooth(cosf(half), 1, facing) * near, w = smooth(cosf(half + 0.4f), 1, facing) * near;
            for (int c = 0; c < 3; c++) { light[k][c] += q[3 + c] * l; wash[k][c] += q[3 + c] * w; }
        }
        for (int c = 0; c < 3; c++) { light[k][c] = sat(light[k][c]) * 1.8f; wash[k][c] = sat(wash[k][c]) * 0.4f; }
    }
    for (int y = 0; y < side; y++) for (int x = 0; x < side; x++) {
        uint8_t *o = out + ((size_t)y * side + x) * 4;
        float px = (x + 0.5f) / scale - center, py = (y + 0.5f) / scale - center, sd = sqrtf(px * px + py * py) - radius;
        float e = (sd + 0.9f) / 1.1f, band = expf(-e * e), inner = expf(-fmaxf(-sd, 0) / 14) * (1 - smooth(-0.6f, 0.2f, sd));
        if (band < 0.004f && inner < 0.004f) { memset(o, 0, 4); continue; }
        float a = atan2f(py, px) / (2 * (float)M_PI);
        if (a < 0) a += 1;
        a *= TURN;
        int k = (int)a;
        if (k >= TURN) k = TURN - 1;
        float t = a - k, color[3];
        for (int c = 0; c < 3; c++) color[c] = mix(light[k][c], light[k + 1][c], t) * band + mix(wash[k][c], wash[k + 1][c], t) * inner;
        for (int c = 0; c < 3; c++) o[2 - c] = byte(color[c]);
        o[3] = byte(max3(color));
    }
}

void ao_club_render(const ao_club *p, const float *drops, int count, int width, int height, uint8_t *out) {
    float mixed[3] = { 0, 0, 0 }, total = 0, dim = p->night * (0.5f - 0.14f * p->bass);
    for (int i = 0; i + 6 < count; i += 7) if (drops[i + 2] >= 0.5f) { for (int c = 0; c < 3; c++) mixed[c] += drops[i + 3 + c]; total++; }
    for (int c = 0; c < 3; c++) mixed[c] = total > 0 ? mixed[c] / total : p->fallback[c];
    for (int y = 0; y < height; y++) for (int x = 0; x < width; x++) {
        float sx = (x + 0.5f) / p->scale, sy = (y + 0.5f) / p->scale, light[3] = { 0, 0, 0 };
        for (int i = 0; i + 6 < count; i += 7) {
            const float *q = drops + i;
            if (q[2] < 0.5f) continue;
            float reach = q[2] * 2.6f, dx = sx - q[0], dy = sy - q[1], far = dx * dx + dy * dy;
            if (far > 9 * reach * reach) continue;
            float l = expf(-far / (reach * reach)) * (0.1f + 0.32f * q[6]);
            for (int c = 0; c < 3; c++) light[c] += q[3 + c] * l;
        }
        float dx = sx - p->avatar[0], dy = sy - p->avatar[1], r = sqrtf(dx * dx + dy * dy) / fmaxf(p->radius, 1);
        if (p->beat > 0.001f && r < 8) for (int c = 0; c < 3; c++) light[c] += mixed[c] * expf(-r * r * 0.2f) * 0.22f * p->beat;
        uint32_t n = ((uint32_t)x * 0x8da6b343u) ^ ((uint32_t)y * 0xd8163841u);
        n ^= n >> 16; n *= 0x7feb352du; n ^= n >> 15;
        float grain = ((n & 65535u) / 65536.0f - 0.5f) / 255;
        uint8_t *o = out + ((size_t)y * width + x) * 4;
        float alpha = dim;
        for (int c = 0; c < 3; c++) { light[c] = fmaxf(light[c] * p->night + grain, 0); }
        // Nothing here adds light over what is under it, so its alpha is at least its colour.
        alpha = fmaxf(alpha, max3(light));
        for (int c = 0; c < 3; c++) o[2 - c] = byte(light[c]);
        o[3] = byte(alpha);
    }
}
