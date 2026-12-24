// Lists the sound devices and the cameras: see include/alkudevices.h.
#if defined(__linux__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#endif
#include "alkudevices.h"
#include <fcntl.h>
#include <linux/videodev2.h>
#include <pulse/pulseaudio.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

typedef struct { void *user; am_device found; int input, asked, done; char standard[512]; } listing;

static void on_source(pa_context *c, const pa_source_info *info, int end, void *user) {
    listing *l = user;
    (void)c;
    if (end) { l->done = 1; return; }
    if (info && info->monitor_of_sink == PA_INVALID_INDEX) l->found(l->user, info->name, info->description ? info->description : info->name, !strcmp(info->name, l->standard));
}
static void on_sink(pa_context *c, const pa_sink_info *info, int end, void *user) {
    listing *l = user;
    (void)c;
    if (end) { l->done = 1; return; }
    if (info) l->found(l->user, info->name, info->description ? info->description : info->name, !strcmp(info->name, l->standard));
}
static void on_server(pa_context *c, const pa_server_info *info, void *user) {
    listing *l = user;
    const char *name = info ? (l->input ? info->default_source_name : info->default_sink_name) : NULL;
    snprintf(l->standard, sizeof l->standard, "%s", name ? name : "");
    pa_operation *o = l->input ? pa_context_get_source_info_list(c, on_source, l) : pa_context_get_sink_info_list(c, on_sink, l);
    if (o) pa_operation_unref(o); else l->done = 1;
}

static long now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

int am_audio_devices(int input, int timeout, void *user, am_device found) {
    listing l = { .user = user, .found = found, .input = input };
    pa_mainloop *loop = pa_mainloop_new();
    pa_context *context = loop ? pa_context_new(pa_mainloop_get_api(loop), "AlkuGram") : NULL;
    int failed = !context || pa_context_connect(context, NULL, PA_CONTEXT_NOAUTOSPAWN, NULL) < 0;
    const long end = now() + timeout;
    while (!failed && !l.done) {
        long left = end - now();
        if (left <= 0 || pa_mainloop_prepare(loop, (int)left * 1000) < 0 || pa_mainloop_poll(loop) < 0 || pa_mainloop_dispatch(loop) < 0) { failed = 1; break; }
        pa_context_state_t state = pa_context_get_state(context);
        if (!PA_CONTEXT_IS_GOOD(state)) failed = 1;
        else if (state == PA_CONTEXT_READY && !l.asked) {
            l.asked = 1;
            pa_operation *o = pa_context_get_server_info(context, on_server, &l);
            if (o) pa_operation_unref(o); else failed = 1;
        }
    }
    if (context) {
        pa_context_disconnect(context);
        pa_context_unref(context);
    }
    if (loop) pa_mainloop_free(loop);
    return failed ? -1 : 0;
}

int am_cameras(int bus, void *user, am_device found) {
    int count = 0;
    for (int i = 0; i < 64; i++) {
        char path[32], name[64], place[64];
        snprintf(path, sizeof path, "/dev/video%d", i);
        int fd = open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) continue;
        struct v4l2_capability c;
        memset(&c, 0, sizeof c);
        int good = ioctl(fd, VIDIOC_QUERYCAP, &c) == 0;
        close(fd);
        __u32 caps = c.capabilities & V4L2_CAP_DEVICE_CAPS ? c.device_caps : c.capabilities;
        if (!good || !(caps & V4L2_CAP_VIDEO_CAPTURE) || !(caps & V4L2_CAP_STREAMING)) continue;
        snprintf(name, sizeof name, "%.32s", (const char *)c.card);
        snprintf(place, sizeof place, "%.32s", (const char *)c.bus_info);
        found(user, bus && *place ? place : path, name, count++ == 0);
    }
    return 0;
}
