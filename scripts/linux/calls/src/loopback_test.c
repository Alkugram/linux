// Two calls in one process, their signaling handed to each other: each must hear the other's tone, not its own, and
// see the other's test picture. Usage: alkucalls-test [version|all] [log file prefix]
// or alkucalls-test devices <input id> <output id>
#include "alkucalls.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct side {
    const char *name;
    struct side *peer;
    alkucalls_call *call;
    volatile int state, frames, width, height, audio, video;
    pthread_mutex_t lock;
    struct { uint8_t *data; int length; } queue[4096];
    int count;
} side;

static void on_state(void *c, int state) { side *s = c; s->state = state; printf("%s: state %d\n", s->name, state); }
static void on_media(void *c, int audio, int video) { side *s = c; s->audio = audio; s->video = video; printf("%s: the other side's audio %d, video %d\n", s->name, audio, video); }
static void on_frame(void *c, const uint8_t *p, int w, int h, int stride) { side *s = c; (void)p; (void)stride; s->frames++; s->width = w; s->height = h; }
static void on_signaling(void *c, const uint8_t *data, int length) {
    side *peer = ((side *)c)->peer;
    pthread_mutex_lock(&peer->lock);
    if (peer->count < 4096) {
        peer->queue[peer->count].data = malloc(length);
        memcpy(peer->queue[peer->count].data, data, length);
        peer->queue[peer->count++].length = length;
    }
    pthread_mutex_unlock(&peer->lock);
}
static void pump(side *s) {
    pthread_mutex_lock(&s->lock);
    int count = s->count;
    s->count = 0;
    static uint8_t *data[4096]; static int lengths[4096];
    for (int i = 0; i < count; i++) { data[i] = s->queue[i].data; lengths[i] = s->queue[i].length; }
    pthread_mutex_unlock(&s->lock);
    for (int i = 0; i < count; i++) { alkucalls_receive_signaling(s->call, data[i], lengths[i]); free(data[i]); }
}

static int run(const char *version, const char *log) {
    static side a, b;
    memset(&a, 0, sizeof a); memset(&b, 0, sizeof b);
    a.name = "caller"; b.name = "callee"; a.peer = &b; b.peer = &a;
    pthread_mutex_init(&a.lock, 0); pthread_mutex_init(&b.lock, 0);
    uint8_t key[256];
    for (int i = 0; i < 256; i++) key[i] = (uint8_t)(i * 37 + 11);
    alkucalls_config config;
    memset(&config, 0, sizeof config);
    config.version = version; config.key = key; config.allow_p2p = 1;
    config.state = on_state; config.remote_media = on_media; config.signaling = on_signaling; config.frame = on_frame;
    char path[512];
    alkucalls_camera *camera = alkucalls_camera_open("test", &a, 0, 0);
    config.outgoing = 1; config.context = &a; config.test_tone = 440; config.camera = camera;
    if (log) { snprintf(path, sizeof path, "%s.caller.log", log); config.log_path = path; }
    a.call = alkucalls_create(&config);
    config.outgoing = 0; config.context = &b; config.test_tone = 1000; config.camera = 0;
    char other[512];
    if (log) { snprintf(other, sizeof other, "%s.callee.log", log); config.log_path = other; }
    b.call = alkucalls_create(&config);
    if (!a.call || !b.call) { printf("%s: not created\n", version); return 1; }
    alkucalls_set_muted(a.call, 0); alkucalls_set_muted(b.call, 0);
    for (int i = 0; i < 1000; i++) { pump(&a); pump(&b); usleep(10000); }
    double a_hears_b = alkucalls_test_level(a.call, 1000), a_hears_a = alkucalls_test_level(a.call, 440);
    double b_hears_a = alkucalls_test_level(b.call, 440), b_hears_b = alkucalls_test_level(b.call, 1000);
    int frames = b.frames, width = b.width, height = b.height;
    alkucalls_set_muted(a.call, 1);
    for (int i = 0; i < 250; i++) { pump(&a); pump(&b); usleep(10000); }
    double muted = alkucalls_test_level(b.call, 440);
    int seen_muted = b.audio == 0;
    int state_a = a.state, state_b = b.state;
    alkucalls_stop(a.call); alkucalls_stop(b.call); alkucalls_camera_close(camera);
    printf("%s: states %d/%d; caller hears 1000 Hz %.3f, itself %.3f; callee hears 440 Hz %.3f, itself %.3f; "
           "callee sees %d frames of %dx%d; after mute 440 Hz %.3f, reported muted %d\n",
           version, state_a, state_b, a_hears_b, a_hears_a, b_hears_a, b_hears_b, frames, width, height, muted, seen_muted);
    int ok = state_a == 1 && state_b == 1 && a_hears_b > 0.05 && b_hears_a > 0.05 && a_hears_a < 0.02 && b_hears_b < 0.02
        && frames > 20 && muted < 0.01 && seen_muted;
    printf("%s: %s\n", version, ok ? "PASS" : "FAIL");
    sleep(2);
    return !ok;
}

// The caller on real devices (PulseAudio): what its microphone records must reach the callee, and the callee's
// 1000 Hz tone must play on its output (the caller of this program records that). See pulse_test.sh.
static void print_device(void *c, const char *id, const char *name) { printf("%s: \"%s\" (%s)\n", (const char *)c, id, name); }
static int run_devices(const char *input, const char *output) {
    static side a, b;
    a.name = "caller"; b.name = "callee"; a.peer = &b; b.peer = &a;
    pthread_mutex_init(&a.lock, 0); pthread_mutex_init(&b.lock, 0);
    alkucalls_audio_devices(1, "input", print_device);
    alkucalls_audio_devices(0, "output", print_device);
    uint8_t key[256];
    for (int i = 0; i < 256; i++) key[i] = (uint8_t)(i * 37 + 11);
    alkucalls_config config;
    memset(&config, 0, sizeof config);
    config.version = "13.0.0"; config.key = key; config.allow_p2p = 1;
    config.state = on_state; config.remote_media = on_media; config.signaling = on_signaling; config.frame = on_frame;
    config.outgoing = 1; config.context = &a; config.input_device = input; config.output_device = output;
    a.call = alkucalls_create(&config);
    config.outgoing = 0; config.context = &b; config.test_tone = 1000; config.input_device = config.output_device = "";
    b.call = alkucalls_create(&config);
    double heard = 0;
    for (int i = 0; i < 1200; i++) {
        pump(&a); pump(&b); usleep(10000);
        double level = alkucalls_test_level(b.call, 440);
        if (level > heard) heard = level;
    }
    alkucalls_stop(a.call); alkucalls_stop(b.call);
    printf("callee hears the caller's microphone (440 Hz) at %.3f: %s\n", heard, heard > 0.02 ? "PASS" : "FAIL");
    return heard <= 0.02;
}

int main(int argc, char **argv) {
    if (alkucalls_abi() != ALKUCALLS_ABI) return 2;
    printf("versions:");
    for (int i = 0; i < alkucalls_version_count(); i++) printf(" %s", alkucalls_version(i));
    printf("; max layer %d\n", alkucalls_max_layer());
    if (argc > 3 && !strcmp(argv[1], "devices")) return run_devices(argv[2], argv[3]);
    int failed = 0;
    if (argc > 1 && strcmp(argv[1], "all")) return run(argv[1], argc > 2 ? argv[2] : 0);
    for (int i = 0; i < alkucalls_version_count(); i++) failed += run(alkucalls_version(i), 0);
    return failed;
}
