// AlkuGram for Linux's media decoders (see include/alkumedia.h).
#include "alkumedia.h"
#include "scale.h"

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
#include <pulse/error.h>
#include <pulse/simple.h>
#include <rlottie_capi.h>
#include <zlib.h>

#include <pthread.h>
#include <time.h>
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <string.h>
#include <unistd.h>

static void quiet(void) {
    static int done = 0;
    if (!done) { done = 1; av_log_set_level(AV_LOG_QUIET); }
}

/// Opens a decoder for a stream: libvpx for VP9 and VP8 when FFmpeg has it (its own decoders drop the alpha plane
/// that video stickers carry), the stream's own codec otherwise.
static AVCodecContext *open_codec(AVStream *stream) {
    const AVCodec *codec = NULL;
    if (stream->codecpar->codec_id == AV_CODEC_ID_VP9) codec = avcodec_find_decoder_by_name("libvpx-vp9");
    if (stream->codecpar->codec_id == AV_CODEC_ID_VP8) codec = avcodec_find_decoder_by_name("libvpx");
    if (!codec) codec = avcodec_find_decoder(stream->codecpar->codec_id);
    if (!codec) return NULL;
    AVCodecContext *context = avcodec_alloc_context3(codec);
    if (!context) return NULL;
    if (avcodec_parameters_to_context(context, stream->codecpar) < 0) { avcodec_free_context(&context); return NULL; }
    context->thread_count = 2;
    if (avcodec_open2(context, codec, NULL) < 0) { avcodec_free_context(&context); return NULL; }
    return context;
}

// MARK: - Sources

struct source_io {
    am_source source;
    int64_t at;
};

static int source_read(void *opaque, uint8_t *out, int count) {
    struct source_io *io = opaque;
    int n = io->source.read(io->source.context, io->at, out, count);
    if (n < 0) return AVERROR_EXIT;
    if (n == 0) return AVERROR_EOF;
    io->at += n;
    return n;
}

static int64_t source_seek(void *opaque, int64_t offset, int whence) {
    struct source_io *io = opaque;
    if (whence & AVSEEK_SIZE) return io->source.size;
    whence &= ~AVSEEK_FORCE;
    int64_t to = whence == SEEK_CUR ? io->at + offset : whence == SEEK_END ? io->source.size + offset : offset;
    if (to < 0) return AVERROR(EINVAL);
    return io->at = to;
}

static void source_close(AVIOContext *pb) {
    if (!pb) return;
    struct source_io *io = pb->opaque;
    if (io->source.release) io->source.release(io->source.context);
    free(io);
    av_freep(&pb->buffer);
    avio_context_free(&pb);
}

/// Opens a file, or a source when there is no path; NULL when neither can be read.
static AVFormatContext *open_format(const char *path, const am_source *source) {
    AVFormatContext *format = NULL;
    if (path) return avformat_open_input(&format, path, NULL, NULL) < 0 ? NULL : format;
    struct source_io *io = calloc(1, sizeof(struct source_io));
    uint8_t *buffer = av_malloc(1 << 15);
    AVIOContext *pb = io && buffer ? avio_alloc_context(buffer, 1 << 15, 0, io, source_read, NULL, source->forward ? NULL : source_seek) : NULL;
    if (!pb) {
        free(io);
        av_free(buffer);
        if (source->release) source->release(source->context);
        return NULL;
    }
    io->source = *source;
    if (source->forward) pb->seekable = 0;
    format = avformat_alloc_context();
    if (!format) { source_close(pb); return NULL; }
    format->pb = pb;
    // Enough to know the streams; every byte more is waited for.
    format->probesize = 1 << 19;
    format->max_analyze_duration = AV_TIME_BASE;
    if (avformat_open_input(&format, NULL, NULL, NULL) < 0) { source_close(pb); return NULL; } // frees the format itself
    return format;
}

static void close_format(AVFormatContext **format) {
    AVIOContext *pb = *format && ((*format)->flags & AVFMT_FLAG_CUSTOM_IO) ? (*format)->pb : NULL;
    avformat_close_input(format);
    source_close(pb);
}

// MARK: - Video frames

struct am_decoder {
    AVFormatContext *format;
    AVCodecContext *codec;
    int stream;
    AVPacket *packet;
    AVFrame *frame;
    struct SwsContext *scale;
    int scaleW, scaleH, scaleFormat, scaleSrcW, scaleSrcH;
    double timeBase;
    double skipUntil;
    int drained;
};

static am_decoder *decoder_open(const char *path, const am_source *source) {
    quiet();
    am_decoder *d = calloc(1, sizeof(am_decoder));
    if (!d) { if (source && source->release) source->release(source->context); return NULL; }
    if (!(d->format = open_format(path, source))) { free(d); return NULL; }
    if (avformat_find_stream_info(d->format, NULL) < 0) goto fail;
    d->stream = av_find_best_stream(d->format, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    if (d->stream < 0) goto fail;
    AVStream *stream = d->format->streams[d->stream];
    for (unsigned i = 0; i < d->format->nb_streams; i++) {
        if ((int)i != d->stream) d->format->streams[i]->discard = AVDISCARD_ALL;
    }
    d->codec = open_codec(stream);
    if (!d->codec) goto fail;
    d->packet = av_packet_alloc();
    d->frame = av_frame_alloc();
    d->timeBase = av_q2d(stream->time_base);
    d->skipUntil = -1;
    return d;
fail:
    close_format(&d->format);
    free(d);
    return NULL;
}

am_decoder *am_decoder_open(const char *path) { return decoder_open(path, NULL); }
am_decoder *am_decoder_open_source(am_source source) { return decoder_open(NULL, &source); }

void am_decoder_info(const am_decoder *d, int *width, int *height, double *duration, double *fps) {
    AVStream *stream = d->format->streams[d->stream];
    if (width) *width = d->codec->width;
    if (height) *height = d->codec->height;
    if (duration) {
        double seconds = 0;
        if (stream->duration != AV_NOPTS_VALUE && stream->duration > 0) seconds = stream->duration * d->timeBase;
        else if (d->format->duration > 0) seconds = (double)d->format->duration / AV_TIME_BASE;
        *duration = seconds;
    }
    if (fps) {
        AVRational rate = stream->avg_frame_rate.num ? stream->avg_frame_rate : stream->r_frame_rate;
        *fps = rate.num && rate.den ? av_q2d(rate) : 0;
    }
}

int am_stream_turns(const AVStream *stream);
int am_decoder_turns(const am_decoder *d) { return am_stream_turns(d->format->streams[d->stream]); }

/// Receives the next decoded frame into d->frame: 0, or -1 at the end.
static int receive(am_decoder *d) {
    for (;;) {
        int r = avcodec_receive_frame(d->codec, d->frame);
        if (r == 0) return 0;
        if (r == AVERROR_EOF) return -1;
        if (r != AVERROR(EAGAIN)) return -1;
        if (d->drained) return -1;
        r = av_read_frame(d->format, d->packet);
        if (r < 0) {
            d->drained = 1;
            avcodec_send_packet(d->codec, NULL);
            continue;
        }
        if (d->packet->stream_index == d->stream) avcodec_send_packet(d->codec, d->packet);
        av_packet_unref(d->packet);
    }
}

double am_decoder_next(am_decoder *d, int width, int height, uint8_t *out) {
    if (width <= 0 || height <= 0) return -1;
    double t;
    for (;;) {
        if (receive(d) < 0) return -1;
        int64_t pts = d->frame->best_effort_timestamp;
        t = pts == AV_NOPTS_VALUE ? 0 : pts * d->timeBase;
        if (d->skipUntil >= 0 && t + 0.001 < d->skipUntil) { av_frame_unref(d->frame); continue; }
        d->skipUntil = -1;
        break;
    }
    AVFrame *f = d->frame;
    if (!d->scale || d->scaleW != width || d->scaleH != height || d->scaleFormat != f->format || d->scaleSrcW != f->width || d->scaleSrcH != f->height) {
        sws_freeContext(d->scale);
        d->scale = sws_getContext(f->width, f->height, f->format, width, height, AV_PIX_FMT_BGRA, SWS_BILINEAR, NULL, NULL, NULL);
        d->scaleW = width; d->scaleH = height; d->scaleFormat = f->format; d->scaleSrcW = f->width; d->scaleSrcH = f->height;
    }
    if (!d->scale) { av_frame_unref(f); return -1; }
    if (scale_to_bgra(d->scale, (const uint8_t *const *)f->data, f->linesize, f->height, out, width, height) < 0) { av_frame_unref(f); return -1; }
    const AVPixFmtDescriptor *desc = av_pix_fmt_desc_get(f->format);
    if (desc && (desc->flags & AV_PIX_FMT_FLAG_ALPHA)) {
        size_t n = (size_t)width * height * 4;
        for (size_t i = 0; i < n; i += 4) {
            unsigned a = out[i + 3];
            if (a == 255) continue;
            out[i] = (uint8_t)((out[i] * a + 127) / 255);
            out[i + 1] = (uint8_t)((out[i + 1] * a + 127) / 255);
            out[i + 2] = (uint8_t)((out[i + 2] * a + 127) / 255);
        }
    } else {
        size_t n = (size_t)width * height * 4;
        for (size_t i = 3; i < n; i += 4) out[i] = 255;
    }
    av_frame_unref(f);
    return t;
}

int am_decoder_seek(am_decoder *d, double seconds) {
    if (seconds < 0) seconds = 0;
    int64_t target = (int64_t)(seconds / d->timeBase);
    AVStream *stream = d->format->streams[d->stream];
    if (stream->start_time != AV_NOPTS_VALUE) target += stream->start_time;
    int r = av_seek_frame(d->format, d->stream, target, AVSEEK_FLAG_BACKWARD);
    if (r < 0) r = av_seek_frame(d->format, d->stream, target, AVSEEK_FLAG_BACKWARD | AVSEEK_FLAG_ANY);
    avcodec_flush_buffers(d->codec);
    d->drained = 0;
    d->skipUntil = seconds > 0.01 ? seconds : -1;
    return r < 0 ? -1 : 0;
}

void am_decoder_skip(am_decoder *d, double seconds) { if (seconds > d->skipUntil) d->skipUntil = seconds; }

void am_decoder_close(am_decoder *d) {
    if (!d) return;
    sws_freeContext(d->scale);
    av_frame_free(&d->frame);
    av_packet_free(&d->packet);
    avcodec_free_context(&d->codec);
    close_format(&d->format);
    free(d);
}

// MARK: - Lottie

struct am_lottie {
    Lottie_Animation *animation;
};

am_lottie *am_lottie_open(const char *path) {
    gzFile file = gzopen(path, "rb");
    if (!file) return NULL;
    size_t capacity = 1 << 16, size = 0;
    char *data = malloc(capacity + 1);
    for (;;) {
        if (!data) { gzclose(file); return NULL; }
        int n = gzread(file, data + size, (unsigned)(capacity - size));
        if (n <= 0) break;
        size += (size_t)n;
        if (size == capacity) {
            if (capacity >= (64u << 20)) break;
            capacity *= 2;
            char *grown = realloc(data, capacity + 1);
            if (!grown) { free(data); data = NULL; continue; }
            data = grown;
        }
    }
    gzclose(file);
    if (!data || size == 0) { free(data); return NULL; }
    data[size] = 0;
    Lottie_Animation *animation = lottie_animation_from_data(data, path, "");
    free(data);
    if (!animation) return NULL;
    am_lottie *l = calloc(1, sizeof(am_lottie));
    l->animation = animation;
    return l;
}

void am_lottie_info(const am_lottie *l, int *width, int *height, int *frames, double *fps) {
    size_t w = 0, h = 0;
    lottie_animation_get_size(l->animation, &w, &h);
    if (width) *width = (int)w;
    if (height) *height = (int)h;
    if (frames) *frames = (int)lottie_animation_get_totalframe(l->animation);
    if (fps) *fps = lottie_animation_get_framerate(l->animation);
}

void am_lottie_render(am_lottie *l, int frame, int width, int height, uint8_t *out) {
    memset(out, 0, (size_t)width * height * 4);
    lottie_animation_render(l->animation, (size_t)frame, (uint32_t *)out, (size_t)width, (size_t)height, (size_t)width * 4);
}

void am_lottie_close(am_lottie *l) {
    if (!l) return;
    lottie_animation_destroy(l->animation);
    free(l);
}

// MARK: - Sound

enum { RATE = 48000, CHANNELS = 2 };

struct am_player {
    pthread_t thread;
    pthread_mutex_t lock;
    pthread_cond_t wake;
    AVFormatContext *format;
    AVCodecContext *codec;
    SwrContext *resample;
    int stream;
    double timeBase;
    double duration;
    int playing, ended, closing, output;
    double seekTo;       // -1: none
    double base;         // the position of the first sample written since the last seek
    double written;      // input samples heard or on their way to the ears since then
    double rate;         // the playback speed
    double volume;       // 0 to 1
    am_stretch *stretch; // the player's thread only
    double skipUntil;
    int16_t *tap;        // the last second of sound decoded, in mono, for who listens to it (am_player_tap); NULL: nobody
    int tapped, tapNew;  // samples in it; 1: they do not go on from the last ones read
    double tapTime;      // the first one's place in the file
    double latency;      // seconds of sound written but not yet heard at `latencyAt`
    double latencyAt;
    pa_simple *pulse;    // the player's thread only: a sound server that hangs must not hold up anyone else
    int triedPulse;
};

static double monotonic(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec + now.tv_nsec / 1e9;
}

static double output_latency(am_player *p) {
    if (!p->pulse) return 0;
    int error = 0;
    pa_usec_t latency = pa_simple_get_latency(p->pulse, &error);
    return latency == (pa_usec_t)-1 ? 0 : latency / 1e6;
}

static void write_samples(am_player *p, uint8_t *data, int samples) {
    pthread_mutex_lock(&p->lock);
    double volume = p->volume;
    pthread_mutex_unlock(&p->lock);
    if (volume != 1) {
        int16_t *s = (int16_t *)data;
        int gain = (int)(volume * volume * 32768); // loudness as it is heard, not as numbers
        for (int i = 0; i < samples * CHANNELS; i++) {
            int v = (s[i] * gain) >> 15;
            s[i] = (int16_t)(v > 32767 ? 32767 : v < -32768 ? -32768 : v);
        }
    }
    if (!p->triedPulse) {
        p->triedPulse = 1;
        pa_sample_spec spec = { .format = PA_SAMPLE_S16LE, .rate = RATE, .channels = CHANNELS };
        pa_buffer_attr attr = { .maxlength = (uint32_t)-1, .tlength = RATE * CHANNELS * 2 / 10, .prebuf = (uint32_t)-1,
                                .minreq = (uint32_t)-1, .fragsize = (uint32_t)-1 };
        int error = 0;
        p->pulse = pa_simple_new(NULL, "AlkuGram", PA_STREAM_PLAYBACK, NULL, "Media", &spec, NULL, &attr, &error);
        p->output = p->pulse != NULL;
    }
    if (p->pulse) {
        int error = 0;
        if (pa_simple_write(p->pulse, data, (size_t)samples * CHANNELS * 2, &error) < 0) {
            pa_simple_free(p->pulse);
            p->pulse = NULL;
            p->output = 0;
        }
    }
    if (!p->pulse) {
        // No sound server: keep time as if it played.
        double seconds = (double)samples / RATE;
        usleep((useconds_t)(seconds * 1e6));
    }
}

static void player_free(am_player *p) {
    if (p->pulse) pa_simple_free(p->pulse);
    swr_free(&p->resample);
    am_stretch_free(p->stretch);
    free(p->tap);
    avcodec_free_context(&p->codec);
    close_format(&p->format);
    pthread_mutex_destroy(&p->lock);
    pthread_cond_destroy(&p->wake);
    free(p);
}

/// Keeps what was decoded for am_player_tapped. `t`: where it is in the file.
static void feed_tap(am_player *p, const int16_t *data, int samples, double t) {
    pthread_mutex_lock(&p->lock);
    if (p->tap && samples <= RATE) {
        if (p->tapped > 0 && fabs(t - (p->tapTime + (double)p->tapped / RATE)) > 0.05) { p->tapped = 0; p->tapNew = 1; }
        if (p->tapped + samples > RATE) { p->tapped = 0; p->tapNew = 1; } // nobody read for a second
        if (p->tapped == 0) p->tapTime = t;
        for (int i = 0; i < samples; i++) p->tap[p->tapped + i] = (int16_t)((data[2 * i] + data[2 * i + 1]) / 2);
        p->tapped += samples;
    }
    pthread_mutex_unlock(&p->lock);
}

void am_player_tap(am_player *p, int on) {
    pthread_mutex_lock(&p->lock);
    if (on && !p->tap) { p->tap = malloc(RATE * sizeof(int16_t)); p->tapped = 0; p->tapNew = 1; }
    if (!on) { free(p->tap); p->tap = NULL; p->tapped = 0; }
    pthread_mutex_unlock(&p->lock);
}

int am_player_tapped(am_player *p, int16_t *out, int max, double *time, int *fresh) {
    pthread_mutex_lock(&p->lock);
    int n = p->tap ? p->tapped < max ? p->tapped : max : 0;
    *time = p->tapTime;
    *fresh = p->tapNew;
    if (n > 0) {
        memcpy(out, p->tap, (size_t)n * sizeof(int16_t));
        memmove(p->tap, p->tap + n, (size_t)(p->tapped - n) * sizeof(int16_t));
        p->tapped -= n;
        p->tapTime += (double)n / RATE;
        p->tapNew = 0;
    }
    pthread_mutex_unlock(&p->lock);
    return n;
}

static void *player_thread(void *arg) {
    am_player *p = arg;
    AVPacket *packet = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    uint8_t *buffer = NULL;
    int bufferSamples = 0;
    int16_t *stretched = NULL;
    int64_t stretchedSamples = 0;
    int drained = 0;
    pthread_mutex_lock(&p->lock);
    while (!p->closing) {
        if (p->seekTo >= 0) {
            double target = p->seekTo;
            p->seekTo = -1;
            p->base = target;
            p->written = 0;
            p->skipUntil = target;
            p->ended = 0;
            // A source may have to wait for the bytes there: nobody waits with it.
            pthread_mutex_unlock(&p->lock);
            int64_t ts = (int64_t)(target / p->timeBase);
            av_seek_frame(p->format, p->stream, ts, AVSEEK_FLAG_BACKWARD);
            avcodec_flush_buffers(p->codec);
            am_stretch_reset(p->stretch);
            if (p->pulse) pa_simple_flush(p->pulse, NULL);
            drained = 0;
            pthread_mutex_lock(&p->lock);
            continue;
        }
        if (!p->playing || p->ended) {
            pthread_cond_wait(&p->wake, &p->lock);
            continue;
        }
        pthread_mutex_unlock(&p->lock);
        int r = avcodec_receive_frame(p->codec, frame);
        if (r == AVERROR(EAGAIN) && !drained) {
            if (av_read_frame(p->format, packet) < 0) {
                drained = 1;
                avcodec_send_packet(p->codec, NULL);
            } else {
                if (packet->stream_index == p->stream) avcodec_send_packet(p->codec, packet);
                av_packet_unref(packet);
            }
            pthread_mutex_lock(&p->lock);
            continue;
        }
        if (r < 0) {
            int64_t rest = am_stretch_bound(p->stretch, 0);
            if (rest > stretchedSamples) {
                free(stretched);
                stretchedSamples = rest;
                stretched = malloc((size_t)rest * CHANNELS * 2);
            }
            int64_t waiting = am_stretch_pending(p->stretch);
            int n = am_stretch_process(p->stretch, NULL, 0, 1, stretched);
            if (n > 0) {
                write_samples(p, (uint8_t *)stretched, n);
                double latency = output_latency(p);
                pthread_mutex_lock(&p->lock);
                p->written += waiting;
                p->latency = latency;
                p->latencyAt = monotonic();
                pthread_mutex_unlock(&p->lock);
            }
            if (p->pulse) pa_simple_drain(p->pulse, NULL);
            pthread_mutex_lock(&p->lock);
            if (p->seekTo < 0) { p->ended = 1; p->playing = 0; }
            continue;
        }
        double t = frame->best_effort_timestamp == AV_NOPTS_VALUE ? -1 : frame->best_effort_timestamp * p->timeBase;
        int skip = t >= 0 && t + (double)frame->nb_samples / frame->sample_rate < p->skipUntil;
        if (!skip) {
            int out = swr_get_out_samples(p->resample, frame->nb_samples);
            if (out > bufferSamples) {
                free(buffer);
                bufferSamples = out;
                buffer = malloc((size_t)bufferSamples * CHANNELS * 2);
            }
            uint8_t *planes[1] = { buffer };
            int samples = swr_convert(p->resample, planes, bufferSamples, (const uint8_t **)frame->extended_data, frame->nb_samples);
            if (samples > 0) {
                pthread_mutex_lock(&p->lock);
                double rate = p->rate;
                pthread_mutex_unlock(&p->lock);
                if (t >= 0) feed_tap(p, (const int16_t *)buffer, samples, t);
                am_stretch_set_rate(p->stretch, rate);
                int64_t room = am_stretch_bound(p->stretch, samples);
                if (room > stretchedSamples) {
                    free(stretched);
                    stretchedSamples = room;
                    stretched = malloc((size_t)room * CHANNELS * 2);
                }
                int64_t waiting = am_stretch_pending(p->stretch);
                int n = am_stretch_process(p->stretch, (const int16_t *)buffer, samples, 0, stretched);
                if (n > 0) write_samples(p, (uint8_t *)stretched, n);
                double latency = output_latency(p);
                pthread_mutex_lock(&p->lock);
                if (p->seekTo < 0) {
                    p->written += (double)(waiting + samples - am_stretch_pending(p->stretch));
                    p->latency = latency;
                    p->latencyAt = monotonic();
                }
                pthread_mutex_unlock(&p->lock);
            }
        }
        av_frame_unref(frame);
        pthread_mutex_lock(&p->lock);
    }
    pthread_mutex_unlock(&p->lock);
    free(buffer);
    free(stretched);
    av_frame_free(&frame);
    av_packet_free(&packet);
    player_free(p); // closed: nobody else has it any more
    return NULL;
}

static am_player *player_open(const char *path, const am_source *source, double start, double duration) {
    quiet();
    am_player *p = calloc(1, sizeof(am_player));
    if (!p) { if (source && source->release) source->release(source->context); return NULL; }
    if (!(p->format = open_format(path, source))) { free(p); return NULL; }
    if (avformat_find_stream_info(p->format, NULL) < 0) goto fail;
    p->stream = av_find_best_stream(p->format, AVMEDIA_TYPE_AUDIO, -1, -1, NULL, 0);
    if (p->stream < 0) goto fail;
    for (unsigned i = 0; i < p->format->nb_streams; i++) {
        if ((int)i != p->stream) p->format->streams[i]->discard = AVDISCARD_ALL;
    }
    AVStream *stream = p->format->streams[p->stream];
    p->codec = open_codec(stream);
    if (!p->codec) goto fail;
    AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO;
    AVChannelLayout in = p->codec->ch_layout;
    if (in.nb_channels == 0) av_channel_layout_default(&in, 1);
    if (swr_alloc_set_opts2(&p->resample, &stereo, AV_SAMPLE_FMT_S16, RATE, &in, p->codec->sample_fmt, p->codec->sample_rate, 0, NULL) < 0
        || swr_init(p->resample) < 0) {
        avcodec_free_context(&p->codec);
        goto fail;
    }
    p->timeBase = av_q2d(stream->time_base);
    if (stream->duration != AV_NOPTS_VALUE && stream->duration > 0) p->duration = stream->duration * p->timeBase;
    else if (p->format->duration > 0) p->duration = (double)p->format->duration / AV_TIME_BASE;
    if (duration > 0) p->duration = duration;
    p->seekTo = -1;
    p->skipUntil = -1;
    // A piece begins at a fragment before `start`; a whole file is read from its beginning.
    if (start > 0 && source && source->forward) p->base = p->skipUntil = start;
    else if (start > 0) p->base = p->seekTo = start;
    p->rate = 1;
    p->volume = 1;
    p->stretch = am_stretch_create();
    pthread_mutex_init(&p->lock, NULL);
    pthread_cond_init(&p->wake, NULL);
    pthread_create(&p->thread, NULL, player_thread, p);
    return p;
fail:
    close_format(&p->format);
    free(p);
    return NULL;
}

am_player *am_player_open(const char *path) { return player_open(path, NULL, 0, 0); }
am_player *am_player_open_source(am_source source, double start, double duration) { return player_open(NULL, &source, start, duration); }

void am_player_play(am_player *p) {
    pthread_mutex_lock(&p->lock);
    if (p->ended) {
        p->ended = 0;
        p->seekTo = 0;
    }
    p->playing = 1;
    pthread_cond_signal(&p->wake);
    pthread_mutex_unlock(&p->lock);
}

void am_player_pause(am_player *p) {
    pthread_mutex_lock(&p->lock);
    p->playing = 0;
    pthread_mutex_unlock(&p->lock);
}

void am_player_seek(am_player *p, double seconds) {
    pthread_mutex_lock(&p->lock);
    p->seekTo = seconds < 0 ? 0 : seconds;
    p->base = p->seekTo;
    p->written = 0;
    p->latency = 0;
    p->ended = 0;
    pthread_cond_signal(&p->wake);
    pthread_mutex_unlock(&p->lock);
}

void am_player_skip(am_player *p, double seconds) {
    pthread_mutex_lock(&p->lock);
    p->base = p->skipUntil = seconds;
    p->written = 0;
    p->latency = 0;
    pthread_mutex_unlock(&p->lock);
}

void am_player_set_rate(am_player *p, double rate) {
    pthread_mutex_lock(&p->lock);
    p->rate = rate;
    pthread_mutex_unlock(&p->lock);
}

void am_player_set_volume(am_player *p, double volume) {
    pthread_mutex_lock(&p->lock);
    p->volume = volume < 0 ? 0 : volume > 1.3 ? 1.3 : volume;
    pthread_mutex_unlock(&p->lock);
}

double am_player_position(am_player *p) {
    pthread_mutex_lock(&p->lock);
    double position = p->base + p->written / RATE;
    double rate = p->rate;
    double latency = p->latency - (monotonic() - p->latencyAt);
    int ended = p->ended;
    pthread_mutex_unlock(&p->lock);
    if (ended) return p->duration > 0 ? p->duration : position;
    if (latency > 0) position -= latency * rate;
    if (position < 0) position = 0;
    if (p->duration > 0 && position > p->duration) position = p->duration;
    return position;
}

double am_player_duration(am_player *p) { return p->duration; }

int am_player_state(am_player *p) {
    pthread_mutex_lock(&p->lock);
    int state = p->ended ? 2 : p->playing ? 1 : 0;
    pthread_mutex_unlock(&p->lock);
    return state;
}

int am_player_has_output(am_player *p) {
    pthread_mutex_lock(&p->lock);
    int output = p->output;
    pthread_mutex_unlock(&p->lock);
    return output;
}

void am_player_close(am_player *p) {
    if (!p) return;
    // The thread may be waiting for a sound server that never answers, so it is not waited for: it frees the player
    // when it gets to it.
    pthread_mutex_lock(&p->lock);
    p->closing = 1;
    pthread_detach(p->thread);
    pthread_cond_signal(&p->wake);
    pthread_mutex_unlock(&p->lock);
}

// MARK: - Gzipped files

char *am_gunzip_file(const char *path, int *size) {
    gzFile file = gzopen(path, "rb");
    if (!file) return NULL;
    size_t capacity = 1 << 16, used = 0;
    char *data = malloc(capacity);
    while (data) {
        if (used + 1 >= capacity) {
            if (capacity >= (32u << 20)) { free(data); data = NULL; break; }
            char *more = realloc(data, capacity * 2);
            if (!more) { free(data); data = NULL; break; }
            data = more;
            capacity *= 2;
        }
        int n = gzread(file, data + used, (unsigned)(capacity - used - 1));
        if (n < 0) { free(data); data = NULL; break; }
        if (n == 0) break;
        used += (size_t)n;
    }
    gzclose(file);
    if (!data) return NULL;
    data[used] = 0;
    *size = (int)used;
    return data;
}

// MARK: - JPEG

int am_jpeg_write(const char *path, const uint8_t *bgra, int width, int height) {
    quiet();
    int result = -1;
    const AVCodec *codec = avcodec_find_encoder(AV_CODEC_ID_MJPEG);
    AVCodecContext *context = codec ? avcodec_alloc_context3(codec) : NULL;
    AVFrame *frame = av_frame_alloc();
    AVPacket *packet = av_packet_alloc();
    struct SwsContext *scale = NULL;
    if (!context || !frame || !packet || width <= 0 || height <= 0) goto end;
    context->width = width; context->height = height;
    context->pix_fmt = AV_PIX_FMT_YUVJ444P;
    context->color_range = AVCOL_RANGE_JPEG;
    context->time_base = (AVRational){ 1, 25 };
    context->flags |= AV_CODEC_FLAG_QSCALE;
    context->global_quality = FF_QP2LAMBDA * 2;
    if (avcodec_open2(context, codec, NULL) < 0) goto end;
    frame->width = width; frame->height = height; frame->format = context->pix_fmt;
    frame->quality = context->global_quality;
    if (av_frame_get_buffer(frame, 0) < 0) goto end;
    scale = sws_getContext(width, height, AV_PIX_FMT_BGRA, width, height, context->pix_fmt, SWS_BILINEAR, NULL, NULL, NULL);
    if (!scale) goto end;
    if (scale_from_bgra(scale, bgra, width, height, frame->data, frame->linesize) < 0) goto end;
    if (avcodec_send_frame(context, frame) < 0 || avcodec_receive_packet(context, packet) < 0) goto end;
    FILE *file = fopen(path, "wb");
    if (!file) goto end;
    if (fwrite(packet->data, 1, packet->size, file) == (size_t)packet->size) result = 0;
    if (fclose(file) != 0) result = -1;
end:
    sws_freeContext(scale);
    av_packet_free(&packet);
    av_frame_free(&frame);
    avcodec_free_context(&context);
    return result;
}
