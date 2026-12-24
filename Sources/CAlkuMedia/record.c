// Recording: see include/alkurecord.h.
#if defined(__linux__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#endif
#include "alkurecord.h"
#include "scale.h"
#include <errno.h>
#include <fcntl.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
#include <linux/videodev2.h>
#include <poll.h>
#include <pulse/pulseaudio.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

// MARK: - Microphone

struct am_mic {
    pa_threaded_mainloop *loop;
    pa_context *context;
    pa_stream *stream;
    char *source;
    am_mic_samples samples;
    am_mic_state state;
    void *user;
    int failed;
};

static void mic_fail(am_mic *m, const char *message) {
    if (m->failed) return;
    m->failed = 1;
    m->state(m->user, -1, message);
}

static void mic_read(pa_stream *stream, size_t bytes, void *user) {
    am_mic *m = user;
    (void)bytes;
    while (pa_stream_readable_size(stream) > 0) {
        const void *data = NULL;
        size_t size = 0;
        if (pa_stream_peek(stream, &data, &size) < 0) { mic_fail(m, pa_strerror(pa_context_errno(m->context))); return; }
        if (size == 0) break;
        if (data) {
            m->samples(m->user, data, (int)(size / 2));
        } else {
            // A hole: the sound that is missing stays as silence, so times stay right.
            int16_t silence[480] = { 0 };
            for (size_t left = size / 2; left > 0;) {
                int n = left > 480 ? 480 : (int)left;
                m->samples(m->user, silence, n);
                left -= (size_t)n;
            }
        }
        pa_stream_drop(stream);
    }
}

static void mic_stream_state(pa_stream *stream, void *user) {
    am_mic *m = user;
    switch (pa_stream_get_state(stream)) {
    case PA_STREAM_READY: m->state(m->user, 1, ""); break;
    case PA_STREAM_FAILED: mic_fail(m, pa_strerror(pa_context_errno(m->context))); break;
    case PA_STREAM_TERMINATED: mic_fail(m, "the microphone was disconnected"); break;
    default: break;
    }
}

static void mic_context_state(pa_context *context, void *user) {
    am_mic *m = user;
    switch (pa_context_get_state(context)) {
    case PA_CONTEXT_READY: {
        pa_sample_spec spec = { .format = PA_SAMPLE_S16LE, .rate = AM_RECORD_RATE, .channels = 1 };
        pa_buffer_attr attr = { .maxlength = (uint32_t)-1, .tlength = (uint32_t)-1, .prebuf = (uint32_t)-1,
                                .minreq = (uint32_t)-1, .fragsize = AM_RECORD_RATE * 2 / 50 };
        m->stream = pa_stream_new(context, "Voice message", &spec, NULL);
        if (!m->stream) { mic_fail(m, pa_strerror(pa_context_errno(context))); return; }
        pa_stream_set_state_callback(m->stream, mic_stream_state, m);
        pa_stream_set_read_callback(m->stream, mic_read, m);
        if (pa_stream_connect_record(m->stream, m->source, &attr, PA_STREAM_ADJUST_LATENCY) < 0) mic_fail(m, pa_strerror(pa_context_errno(context)));
        break;
    }
    case PA_CONTEXT_FAILED:
    case PA_CONTEXT_TERMINATED: mic_fail(m, pa_strerror(pa_context_errno(context))); break;
    default: break;
    }
}

am_mic *am_mic_open(const char *source, am_mic_samples samples, am_mic_state state, void *user) {
    am_mic *m = calloc(1, sizeof(am_mic));
    if (!m) return NULL;
    m->samples = samples;
    m->state = state;
    m->user = user;
    m->source = source && *source ? strdup(source) : NULL;
    m->loop = pa_threaded_mainloop_new();
    m->context = m->loop ? pa_context_new(pa_threaded_mainloop_get_api(m->loop), "AlkuGram") : NULL;
    if (!m->context) { am_mic_close(m); return NULL; }
    pa_context_set_state_callback(m->context, mic_context_state, m);
    // A refused connection is told through the state callback as well; an early failure must not come before we return.
    pa_threaded_mainloop_lock(m->loop);
    int connected = pa_context_connect(m->context, NULL, PA_CONTEXT_NOAUTOSPAWN, NULL);
    if (connected < 0) mic_fail(m, pa_strerror(pa_context_errno(m->context)));
    pa_threaded_mainloop_start(m->loop);
    pa_threaded_mainloop_unlock(m->loop);
    return m;
}

void am_mic_close(am_mic *m) {
    if (!m) return;
    if (m->loop) {
        pa_threaded_mainloop_lock(m->loop);
        m->failed = 1;
        if (m->stream) {
            pa_stream_set_state_callback(m->stream, NULL, NULL);
            pa_stream_set_read_callback(m->stream, NULL, NULL);
            pa_stream_disconnect(m->stream);
            pa_stream_unref(m->stream);
        }
        if (m->context) {
            pa_context_set_state_callback(m->context, NULL, NULL);
            // Closing the connection ends the recording on the server too, whatever is still queued.
            pa_context_disconnect(m->context);
            pa_context_unref(m->context);
        }
        pa_threaded_mainloop_unlock(m->loop);
        pa_threaded_mainloop_stop(m->loop);
        pa_threaded_mainloop_free(m->loop);
    }
    free(m->source);
    free(m);
}

// MARK: - Encoding

/// An encoder writing to one stream of a file, fed whole frames.
static int write_packets(AVFormatContext *format, AVCodecContext *codec, AVStream *stream, AVFrame *frame, AVPacket *packet) {
    int r = avcodec_send_frame(codec, frame);
    if (r < 0 && r != AVERROR_EOF) return r;
    while ((r = avcodec_receive_packet(codec, packet)) >= 0) {
        av_packet_rescale_ts(packet, codec->time_base, stream->time_base);
        packet->stream_index = stream->index;
        r = av_interleaved_write_frame(format, packet);
        if (r < 0) return r;
    }
    return r == AVERROR(EAGAIN) || r == AVERROR_EOF ? 0 : r;
}

static AVStream *add_stream(AVFormatContext *format, AVCodecContext *codec) {
    AVStream *stream = avformat_new_stream(format, NULL);
    if (!stream || avcodec_parameters_from_context(stream->codecpar, codec) < 0) return NULL;
    stream->time_base = codec->time_base;
    return stream;
}

int am_voice_encode(const char *pcm, int64_t offset, int64_t first, int64_t count, const char *out) {
    if (count <= 0 || first < 0) return -1;
    int result = -1, wrote = 0;
    FILE *in = fopen(pcm, "rb");
    if (!in) return -1;
    AVFormatContext *format = NULL;
    AVCodecContext *codec = NULL;
    AVFrame *frame = av_frame_alloc();
    AVPacket *packet = av_packet_alloc();
    AVDictionary *options = NULL;
    if (fseeko(in, offset + first * 2, SEEK_SET) != 0) goto done;
    const AVCodec *encoder = avcodec_find_encoder_by_name("libopus");
    if (!encoder || avformat_alloc_output_context2(&format, NULL, "ogg", out) < 0) goto done;
    codec = avcodec_alloc_context3(encoder);
    codec->sample_rate = AM_RECORD_RATE;
    codec->sample_fmt = AV_SAMPLE_FMT_S16;
    codec->ch_layout = (AVChannelLayout)AV_CHANNEL_LAYOUT_MONO;
    codec->bit_rate = 32000;
    codec->time_base = (AVRational){ 1, AM_RECORD_RATE };
    av_dict_set(&options, "application", "audio", 0);
    av_dict_set(&options, "frame_duration", "60", 0);
    if (avcodec_open2(codec, encoder, &options) < 0) goto done;
    AVStream *stream = add_stream(format, codec);
    if (!stream || avio_open(&format->pb, out, AVIO_FLAG_WRITE) < 0) goto done;
    wrote = 1;
    if (avformat_write_header(format, NULL) < 0) goto done;
    int size = codec->frame_size > 0 ? codec->frame_size : 2880;
    int64_t at = 0;
    while (at < count) {
        int n = count - at < size ? (int)(count - at) : size;
        av_frame_unref(frame);
        frame->nb_samples = n;
        frame->format = codec->sample_fmt;
        frame->sample_rate = AM_RECORD_RATE;
        av_channel_layout_copy(&frame->ch_layout, &codec->ch_layout);
        if (av_frame_get_buffer(frame, 0) < 0) goto done;
        if (fread(frame->data[0], 2, (size_t)n, in) != (size_t)n) goto done;
        frame->pts = at;
        if (write_packets(format, codec, stream, frame, packet) < 0) goto done;
        at += n;
    }
    if (write_packets(format, codec, stream, NULL, packet) < 0 || av_write_trailer(format) < 0) goto done;
    result = 0;
done:
    fclose(in);
    av_dict_free(&options);
    av_frame_free(&frame);
    av_packet_free(&packet);
    avcodec_free_context(&codec);
    if (format) {
        if (format->pb && avio_closep(&format->pb) < 0) result = -1;
        avformat_free_context(format);
    }
    if (result != 0 && wrote) unlink(out);
    return result;
}

// MARK: - Camera

#define CAMERA_BUFFERS 4

struct am_camera {
    int fd;
    uint32_t pixel;
    int width, height, stride;
    struct { void *data; size_t size; } buffers[CAMERA_BUFFERS];
    int count;
    AVCodecContext *jpeg;
    AVPacket *packet;
    AVFrame *frame;
    struct SwsContext *scale;
};

static int camera_ioctl(int fd, unsigned long request, void *arg) {
    int r;
    do { r = ioctl(fd, request, arg); } while (r < 0 && errno == EINTR);
    return r;
}

static int camera_captures(int fd) {
    struct v4l2_capability capability = { 0 };
    if (camera_ioctl(fd, VIDIOC_QUERYCAP, &capability) < 0) return 0;
    uint32_t caps = capability.capabilities & V4L2_CAP_DEVICE_CAPS ? capability.device_caps : capability.capabilities;
    return (caps & V4L2_CAP_VIDEO_CAPTURE) && (caps & V4L2_CAP_STREAMING);
}

int am_camera_find(char *out, int size) {
    for (int i = 0; i < 64; i++) {
        char path[32];
        snprintf(path, sizeof(path), "/dev/video%d", i);
        int fd = open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) continue;
        int good = camera_captures(fd);
        close(fd);
        if (good) { snprintf(out, (size_t)size, "%s", path); return 0; }
    }
    return -1;
}

am_camera *am_camera_open(const char *device, char *error, int errorSize) { return am_camera_open_photo(device, 640, 480, error, errorSize); }

am_camera *am_camera_open_photo(const char *device, int width, int height, char *error, int errorSize) {
    const char *why = "";
    am_camera *c = calloc(1, sizeof(am_camera));
    if (!c) return NULL;
    c->fd = open(device, O_RDWR | O_NONBLOCK | O_CLOEXEC);
    if (c->fd < 0) { why = strerror(errno); goto fail; }
    if (!camera_captures(c->fd)) { why = "not a camera"; goto fail; }
    static const uint32_t pixels[] = { V4L2_PIX_FMT_MJPEG, V4L2_PIX_FMT_YUYV, V4L2_PIX_FMT_NV12, V4L2_PIX_FMT_YUV420 };
    struct v4l2_format format;
    int found = 0;
    for (int i = 0; i < 4 && !found; i++) {
        memset(&format, 0, sizeof(format));
        format.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        format.fmt.pix.width = (uint32_t)width;
        format.fmt.pix.height = (uint32_t)height;
        format.fmt.pix.pixelformat = pixels[i];
        format.fmt.pix.field = V4L2_FIELD_ANY;
        if (camera_ioctl(c->fd, VIDIOC_S_FMT, &format) < 0) {
            if (errno == EBUSY) { why = strerror(errno); goto fail; }
            continue;
        }
        found = format.fmt.pix.pixelformat == pixels[i];
    }
    if (!found) { why = "no known picture format"; goto fail; }
    c->pixel = format.fmt.pix.pixelformat;
    c->width = (int)format.fmt.pix.width;
    c->height = (int)format.fmt.pix.height;
    c->stride = (int)format.fmt.pix.bytesperline;
    struct v4l2_streamparm rate = { .type = V4L2_BUF_TYPE_VIDEO_CAPTURE };
    rate.parm.capture.timeperframe = (struct v4l2_fract){ 1, 30 };
    camera_ioctl(c->fd, VIDIOC_S_PARM, &rate);
    struct v4l2_requestbuffers request = { .count = CAMERA_BUFFERS, .type = V4L2_BUF_TYPE_VIDEO_CAPTURE, .memory = V4L2_MEMORY_MMAP };
    if (camera_ioctl(c->fd, VIDIOC_REQBUFS, &request) < 0 || request.count < 1) { why = strerror(errno); goto fail; }
    int count = request.count > CAMERA_BUFFERS ? CAMERA_BUFFERS : (int)request.count;
    for (int i = 0; i < count; i++) {
        struct v4l2_buffer buffer = { .index = (uint32_t)i, .type = V4L2_BUF_TYPE_VIDEO_CAPTURE, .memory = V4L2_MEMORY_MMAP };
        if (camera_ioctl(c->fd, VIDIOC_QUERYBUF, &buffer) < 0) { why = strerror(errno); goto fail; }
        void *data = mmap(NULL, buffer.length, PROT_READ | PROT_WRITE, MAP_SHARED, c->fd, buffer.m.offset);
        if (data == MAP_FAILED) { why = strerror(errno); goto fail; }
        c->buffers[i].data = data;
        c->buffers[i].size = buffer.length;
        c->count = i + 1;
        if (camera_ioctl(c->fd, VIDIOC_QBUF, &buffer) < 0) { why = strerror(errno); goto fail; }
    }
    c->frame = av_frame_alloc();
    c->packet = av_packet_alloc();
    if (c->pixel == V4L2_PIX_FMT_MJPEG) {
        const AVCodec *decoder = avcodec_find_decoder(AV_CODEC_ID_MJPEG);
        c->jpeg = decoder ? avcodec_alloc_context3(decoder) : NULL;
        if (!c->jpeg || avcodec_open2(c->jpeg, decoder, NULL) < 0) { why = "no JPEG decoder"; goto fail; }
    }
    enum v4l2_buf_type type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    if (camera_ioctl(c->fd, VIDIOC_STREAMON, &type) < 0) { why = strerror(errno); goto fail; }
    return c;
fail:
    if (error && errorSize > 0) snprintf(error, (size_t)errorSize, "%s", why);
    am_camera_close(c);
    return NULL;
}

/// The full-range YUVJ formats of JPEG under their plain names, which swscale wants.
static enum AVPixelFormat plain_format(int format) {
    switch (format) {
    case AV_PIX_FMT_YUVJ420P: return AV_PIX_FMT_YUV420P;
    case AV_PIX_FMT_YUVJ422P: return AV_PIX_FMT_YUV422P;
    case AV_PIX_FMT_YUVJ444P: return AV_PIX_FMT_YUV444P;
    default: return (enum AVPixelFormat)format;
    }
}

/// The middle of a picture with the shape of toWidth × toHeight, scaled to that size in BGRA.
static int middle(struct SwsContext **scale, uint8_t *const data[4], const int stride[4], int width, int height, enum AVPixelFormat format, int full, int toWidth, int toHeight, uint8_t *out) {
    // Even offsets, so that half-size colour planes stay in step.
    int wide = (int64_t)width * toHeight > (int64_t)height * toWidth;
    int w = (wide ? (int)((int64_t)height * toWidth / toHeight) : width) & ~1, h = (wide ? height : (int)((int64_t)width * toHeight / toWidth)) & ~1;
    int x = ((width - w) / 2) & ~1, y = ((height - h) / 2) & ~1;
    const AVPixFmtDescriptor *d = av_pix_fmt_desc_get(format);
    if (!d || w <= 0 || h <= 0) return -1;
    const uint8_t *planes[4] = { 0 };
    for (int i = 0; i < d->nb_components; i++) {
        int p = d->comp[i].plane, chroma = i == 1 || i == 2;
        int px = chroma ? x >> d->log2_chroma_w : x, py = chroma ? y >> d->log2_chroma_h : y;
        const uint8_t *at = data[p] + py * stride[p] + px * d->comp[i].step;
        if (!planes[p] || at < planes[p]) planes[p] = at;
    }
    *scale = sws_getCachedContext(*scale, w, h, format, toWidth, toHeight, AV_PIX_FMT_BGRA, SWS_BILINEAR, NULL, NULL, NULL);
    if (!*scale) return -1;
    const int *table = sws_getCoefficients(SWS_CS_ITU601);
    sws_setColorspaceDetails(*scale, table, full, table, 1, 0, 1 << 16, 1 << 16);
    if (scale_to_bgra(*scale, planes, stride, h, out, toWidth, toHeight) < 0) return -1;
    for (int i = 3; i < toWidth * toHeight * 4; i += 4) out[i] = 255;
    return 0;
}

static int square(struct SwsContext **scale, uint8_t *const data[4], const int stride[4], int width, int height, enum AVPixelFormat format, int full, int side, uint8_t *out) {
    return middle(scale, data, stride, width, height, format, full, side, side, out);
}

static int camera_picture(am_camera *c, const uint8_t *data, int bytes, int width, int height, uint8_t *out) {
    if (c->pixel == V4L2_PIX_FMT_MJPEG) {
        if (av_new_packet(c->packet, bytes) < 0) return -1;
        memcpy(c->packet->data, data, (size_t)bytes);
        int r = avcodec_send_packet(c->jpeg, c->packet);
        av_packet_unref(c->packet);
        if (r < 0 || avcodec_receive_frame(c->jpeg, c->frame) < 0) return -1;
        r = middle(&c->scale, c->frame->data, c->frame->linesize, c->frame->width, c->frame->height, plain_format(c->frame->format), 1, width, height, out);
        av_frame_unref(c->frame);
        return r;
    }
    enum AVPixelFormat format = c->pixel == V4L2_PIX_FMT_YUYV ? AV_PIX_FMT_YUYV422 : c->pixel == V4L2_PIX_FMT_NV12 ? AV_PIX_FMT_NV12 : AV_PIX_FMT_YUV420P;
    int stride = c->stride > 0 ? c->stride : format == AV_PIX_FMT_YUYV422 ? c->width * 2 : c->width;
    int64_t needed = format == AV_PIX_FMT_YUYV422 ? (int64_t)stride * c->height : (int64_t)stride * c->height * 3 / 2;
    if (bytes < needed) return -1;
    uint8_t *base = (uint8_t *)data;
    uint8_t *planes[4] = { base };
    int strides[4] = { stride };
    if (format != AV_PIX_FMT_YUYV422) {
        planes[1] = base + (int64_t)stride * c->height;
        strides[1] = format == AV_PIX_FMT_NV12 ? stride : stride / 2;
        if (format == AV_PIX_FMT_YUV420P) {
            planes[2] = planes[1] + (int64_t)strides[1] * (c->height / 2);
            strides[2] = strides[1];
        }
    }
    return middle(&c->scale, planes, strides, c->width, c->height, format, 0, width, height, out);
}

void am_camera_size(const am_camera *c, int *width, int *height) { *width = c->width; *height = c->height; }

int am_camera_read(am_camera *c, int timeout, int side, uint8_t *out) { return am_camera_read_photo(c, timeout, side, side, out); }

int am_camera_read_photo(am_camera *c, int timeout, int width, int height, uint8_t *out) {
    struct pollfd wait = { .fd = c->fd, .events = POLLIN };
    int r = poll(&wait, 1, timeout);
    if (r == 0 || (r < 0 && errno == EINTR)) return 0;
    if (r < 0 || (wait.revents & (POLLERR | POLLHUP | POLLNVAL))) return -1;
    struct v4l2_buffer buffer = { .type = V4L2_BUF_TYPE_VIDEO_CAPTURE, .memory = V4L2_MEMORY_MMAP };
    if (camera_ioctl(c->fd, VIDIOC_DQBUF, &buffer) < 0) return errno == EAGAIN || errno == EIO ? 0 : -1;
    int done = 0;
    if (buffer.index < (uint32_t)c->count && !(buffer.flags & V4L2_BUF_FLAG_ERROR)) {
        size_t used = buffer.bytesused <= c->buffers[buffer.index].size ? buffer.bytesused : c->buffers[buffer.index].size;
        done = camera_picture(c, c->buffers[buffer.index].data, (int)used, width, height, out) == 0;
    }
    if (camera_ioctl(c->fd, VIDIOC_QBUF, &buffer) < 0) return -1;
    return done;
}

void am_camera_close(am_camera *c) {
    if (!c) return;
    if (c->fd >= 0) {
        enum v4l2_buf_type type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        camera_ioctl(c->fd, VIDIOC_STREAMOFF, &type);
        for (int i = 0; i < c->count; i++) munmap(c->buffers[i].data, c->buffers[i].size);
        close(c->fd);
    }
    avcodec_free_context(&c->jpeg);
    av_packet_free(&c->packet);
    av_frame_free(&c->frame);
    sws_freeContext(c->scale);
    free(c);
}

// MARK: - Pictures kept while recording

struct am_packer {
    int side;
    AVCodecContext *encoder, *decoder;
    struct SwsContext *in, *out;
    AVFrame *frame;
    AVPacket *packet;
    int64_t count;
};

am_packer *am_packer_create(int side) {
    am_packer *p = calloc(1, sizeof(am_packer));
    if (!p) return NULL;
    p->side = side;
    p->frame = av_frame_alloc();
    p->packet = av_packet_alloc();
    const AVCodec *encoder = avcodec_find_encoder(AV_CODEC_ID_MJPEG), *decoder = avcodec_find_decoder(AV_CODEC_ID_MJPEG);
    if (!encoder || !decoder) goto fail;
    p->encoder = avcodec_alloc_context3(encoder);
    p->encoder->width = p->encoder->height = side;
    p->encoder->pix_fmt = AV_PIX_FMT_YUVJ420P;
    p->encoder->color_range = AVCOL_RANGE_JPEG;
    p->encoder->time_base = (AVRational){ 1, 30 };
    p->encoder->flags |= AV_CODEC_FLAG_QSCALE;
    p->encoder->global_quality = 3 * FF_QP2LAMBDA;
    p->encoder->thread_count = 1; // a packet for each picture, at once
    p->decoder = avcodec_alloc_context3(decoder);
    p->decoder->thread_count = 1;
    if (avcodec_open2(p->encoder, encoder, NULL) < 0 || avcodec_open2(p->decoder, decoder, NULL) < 0) goto fail;
    return p;
fail:
    am_packer_free(p);
    return NULL;
}

static int bgra_to_frame(struct SwsContext **scale, const uint8_t *bgra, int side, AVFrame *frame, enum AVPixelFormat format, int full) {
    av_frame_unref(frame);
    frame->width = frame->height = side;
    frame->format = format;
    if (av_frame_get_buffer(frame, 0) < 0) return -1;
    *scale = sws_getCachedContext(*scale, side, side, AV_PIX_FMT_BGRA, side, side, plain_format(format), SWS_BILINEAR, NULL, NULL, NULL);
    if (!*scale) return -1;
    const int *table = sws_getCoefficients(SWS_CS_ITU601);
    sws_setColorspaceDetails(*scale, table, 1, table, full, 0, 1 << 16, 1 << 16);
    return scale_from_bgra(*scale, bgra, side, side, frame->data, frame->linesize);
}

int am_packer_pack(am_packer *p, const uint8_t *bgra, const uint8_t **data) {
    if (bgra_to_frame(&p->in, bgra, p->side, p->frame, AV_PIX_FMT_YUVJ420P, 1) < 0) return -1;
    p->frame->pts = p->count++;
    p->frame->quality = p->encoder->global_quality;
    p->frame->color_range = AVCOL_RANGE_JPEG;
    av_packet_unref(p->packet);
    if (avcodec_send_frame(p->encoder, p->frame) < 0 || avcodec_receive_packet(p->encoder, p->packet) < 0) return -1;
    *data = p->packet->data;
    return p->packet->size;
}

int am_packer_unpack(am_packer *p, const uint8_t *data, int size, uint8_t *bgra) {
    AVPacket *packet = av_packet_alloc();
    if (!packet || av_new_packet(packet, size) < 0) { av_packet_free(&packet); return -1; }
    memcpy(packet->data, data, (size_t)size);
    int r = avcodec_send_packet(p->decoder, packet);
    av_packet_free(&packet);
    av_frame_unref(p->frame);
    if (r < 0 || avcodec_receive_frame(p->decoder, p->frame) < 0) return -1;
    if (p->frame->width != p->side || p->frame->height != p->side) return -1;
    return square(&p->out, p->frame->data, p->frame->linesize, p->side, p->side, plain_format(p->frame->format), 1, p->side, bgra);
}

void am_packer_free(am_packer *p) {
    if (!p) return;
    avcodec_free_context(&p->encoder);
    avcodec_free_context(&p->decoder);
    sws_freeContext(p->in);
    sws_freeContext(p->out);
    av_frame_free(&p->frame);
    av_packet_free(&p->packet);
    free(p);
}

// MARK: - Round video messages

struct am_round {
    char *path;
    int side, failed;
    AVFormatContext *format;
    AVCodecContext *video, *audio;
    AVStream *videoStream, *audioStream;
    struct SwsContext *scale;
    AVFrame *picture, *sound;
    AVPacket *packet;
    int64_t lastPicture, heard;
    int16_t *rest;
    int restCount;
};

static AVCodecContext *open_h264(int side, int rate, int global) {
    // x264 where FFmpeg has it, else whatever H.264 encoder takes plain pictures.
    static const char *names[] = { "libx264", "libopenh264" };
    for (int i = 0; i < 2; i++) {
        const AVCodec *encoder = avcodec_find_encoder_by_name(names[i]);
        if (!encoder) continue;
        AVCodecContext *c = avcodec_alloc_context3(encoder);
        c->width = c->height = side;
        c->pix_fmt = AV_PIX_FMT_YUV420P;
        c->time_base = (AVRational){ 1, 90000 };
        c->framerate = (AVRational){ 30, 1 };
        c->bit_rate = rate;
        c->rc_max_rate = rate;
        c->rc_buffer_size = rate * 2;
        c->gop_size = 60;
        c->color_range = AVCOL_RANGE_MPEG;
        c->colorspace = AVCOL_SPC_SMPTE170M;
        if (global) c->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
        AVDictionary *options = NULL;
        if (i == 0) av_dict_set(&options, "preset", "veryfast", 0);
        int r = avcodec_open2(c, encoder, &options);
        av_dict_free(&options);
        if (r >= 0) return c;
        avcodec_free_context(&c);
    }
    return NULL;
}

am_round *am_round_create(const char *path, int side, int videoRate, int audioRate) {
    am_round *r = calloc(1, sizeof(am_round));
    if (!r) return NULL;
    r->path = strdup(path);
    r->side = side;
    r->lastPicture = -1;
    r->picture = av_frame_alloc();
    r->sound = av_frame_alloc();
    r->packet = av_packet_alloc();
    AVDictionary *options = NULL;
    if (avformat_alloc_output_context2(&r->format, NULL, "mp4", path) < 0) goto fail;
    int global = r->format->oformat->flags & AVFMT_GLOBALHEADER;
    r->video = open_h264(side, videoRate, global);
    const AVCodec *aac = avcodec_find_encoder(AV_CODEC_ID_AAC);
    if (!r->video) goto fail;
    if (audioRate > 0) {
        if (!aac) goto fail;
        r->audio = avcodec_alloc_context3(aac);
        r->audio->sample_rate = AM_RECORD_RATE;
        r->audio->sample_fmt = AV_SAMPLE_FMT_FLTP;
        r->audio->ch_layout = (AVChannelLayout)AV_CHANNEL_LAYOUT_MONO;
        r->audio->bit_rate = audioRate;
        r->audio->time_base = (AVRational){ 1, AM_RECORD_RATE };
        if (global) r->audio->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
        if (avcodec_open2(r->audio, aac, NULL) < 0) goto fail;
        r->rest = malloc((size_t)r->audio->frame_size * 2);
        if (!r->rest) goto fail;
    }
    r->videoStream = add_stream(r->format, r->video);
    if (r->audio) r->audioStream = add_stream(r->format, r->audio);
    if (!r->videoStream || (r->audio && !r->audioStream) || avio_open(&r->format->pb, path, AVIO_FLAG_WRITE) < 0) goto fail;
    av_dict_set(&options, "movflags", "+faststart", 0);
    int h = avformat_write_header(r->format, &options);
    av_dict_free(&options);
    if (h < 0) goto fail;
    return r;
fail:
    r->failed = 2; // no header: no trailer either
    am_round_finish(r);
    return NULL;
}

int am_round_picture(am_round *r, const uint8_t *bgra, double seconds) {
    if (r->failed) return -1;
    int64_t pts = (int64_t)(seconds * 90000);
    if (pts <= r->lastPicture) return 0;
    if (bgra_to_frame(&r->scale, bgra, r->side, r->picture, AV_PIX_FMT_YUV420P, 0) < 0) { r->failed = 1; return -1; }
    r->picture->pts = pts;
    r->lastPicture = pts;
    if (write_packets(r->format, r->video, r->videoStream, r->picture, r->packet) < 0) { r->failed = 1; return -1; }
    return 0;
}

static int round_sound(am_round *r, int count) {
    av_frame_unref(r->sound);
    r->sound->nb_samples = count;
    r->sound->format = AV_SAMPLE_FMT_FLTP;
    r->sound->sample_rate = AM_RECORD_RATE;
    av_channel_layout_copy(&r->sound->ch_layout, &r->audio->ch_layout);
    if (av_frame_get_buffer(r->sound, 0) < 0) return -1;
    float *out = (float *)r->sound->data[0];
    for (int i = 0; i < count; i++) out[i] = r->rest[i] / 32768.0f;
    r->sound->pts = r->heard;
    r->heard += count;
    r->restCount = 0;
    return write_packets(r->format, r->audio, r->audioStream, r->sound, r->packet);
}

int am_round_sound(am_round *r, const int16_t *samples, int count) {
    if (r->failed || !r->audio) return -1;
    int size = r->audio->frame_size;
    while (count > 0) {
        int n = size - r->restCount < count ? size - r->restCount : count;
        memcpy(r->rest + r->restCount, samples, (size_t)n * 2);
        r->restCount += n;
        samples += n;
        count -= n;
        if (r->restCount == size && round_sound(r, size) < 0) { r->failed = 1; return -1; }
    }
    return 0;
}

int am_round_finish(am_round *r) {
    if (!r) return -1;
    int opened = r->format && r->format->pb;
    if (!r->failed && r->lastPicture < 0) r->failed = 1;
    if (!r->failed && r->restCount > 0 && round_sound(r, r->restCount) < 0) r->failed = 1;
    if (!r->failed && write_packets(r->format, r->video, r->videoStream, NULL, r->packet) < 0) r->failed = 1;
    if (!r->failed && r->audio && write_packets(r->format, r->audio, r->audioStream, NULL, r->packet) < 0) r->failed = 1;
    if (r->failed != 2 && av_write_trailer(r->format) < 0) r->failed = 1;
    if (opened && avio_closep(&r->format->pb) < 0) r->failed = 1;
    int failed = r->failed;
    if (failed && opened) unlink(r->path);
    avcodec_free_context(&r->video);
    avcodec_free_context(&r->audio);
    sws_freeContext(r->scale);
    av_frame_free(&r->picture);
    av_frame_free(&r->sound);
    av_packet_free(&r->packet);
    if (r->format) avformat_free_context(r->format);
    free(r->rest);
    free(r->path);
    free(r);
    return failed ? -1 : 0;
}
