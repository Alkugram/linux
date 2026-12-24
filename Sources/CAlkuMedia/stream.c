// A live stream's sound (see include/alkustream.h).
#define _GNU_SOURCE
#include "alkustream.h"
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libswresample/swresample.h>
#include <pulse/simple.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

int am_memory_file(const void *data, long size) {
    int file = memfd_create("alkugram-stream", MFD_CLOEXEC);
    if (file < 0) return -1;
    for (long at = 0; at < size;) {
        ssize_t n = write(file, (const char *)data + at, (size_t)(size - at));
        if (n <= 0) { close(file); return -1; }
        at += n;
    }
    lseek(file, 0, SEEK_SET);
    return file;
}

enum { SOUND_RATE = 48000, SOUND_CHANNELS = 2 };

struct am_sound {
    AVCodecContext *codec;
    SwrContext *resample;
    AVCodecParameters *parameters;
    int16_t *samples;
    int count, capacity;
    pa_simple *output;
};

am_sound *am_sound_create(void) {
    av_log_set_level(AV_LOG_QUIET);
    return calloc(1, sizeof(am_sound));
}

static void close_codec(am_sound *s) {
    avcodec_free_context(&s->codec);
    swr_free(&s->resample);
    avcodec_parameters_free(&s->parameters);
}

static int same(const AVCodecParameters *a, const AVCodecParameters *b) {
    return a->codec_id == b->codec_id && a->sample_rate == b->sample_rate && a->ch_layout.nb_channels == b->ch_layout.nb_channels
        && a->extradata_size == b->extradata_size && (a->extradata_size == 0 || memcmp(a->extradata, b->extradata, a->extradata_size) == 0);
}

static int open_sound(am_sound *s, AVStream *stream) {
    if (s->codec && same(s->parameters, stream->codecpar)) return 0;
    close_codec(s);
    const AVCodec *codec = avcodec_find_decoder(stream->codecpar->codec_id);
    s->parameters = avcodec_parameters_alloc();
    s->codec = codec ? avcodec_alloc_context3(codec) : NULL;
    if (!s->codec || !s->parameters || avcodec_parameters_copy(s->parameters, stream->codecpar) < 0
        || avcodec_parameters_to_context(s->codec, stream->codecpar) < 0 || avcodec_open2(s->codec, codec, NULL) < 0) {
        close_codec(s);
        return -1;
    }
    return 0;
}

static int append(am_sound *s, AVFrame *frame) {
    if (!s->resample) {
        AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO, in = frame->ch_layout;
        if (in.nb_channels == 0) av_channel_layout_default(&in, 1);
        if (swr_alloc_set_opts2(&s->resample, &stereo, AV_SAMPLE_FMT_S16, SOUND_RATE, &in, frame->format, frame->sample_rate, 0, NULL) < 0
            || swr_init(s->resample) < 0) { swr_free(&s->resample); return -1; }
    }
    int room = swr_get_out_samples(s->resample, frame->nb_samples);
    if (room < 0) return -1;
    if (s->count + room > s->capacity) {
        int capacity = (s->count + room) * 2;
        int16_t *grown = realloc(s->samples, (size_t)capacity * SOUND_CHANNELS * sizeof(int16_t));
        if (!grown) return -1;
        s->samples = grown;
        s->capacity = capacity;
    }
    uint8_t *out = (uint8_t *)(s->samples + s->count * SOUND_CHANNELS);
    int made = swr_convert(s->resample, &out, room, (const uint8_t **)frame->extended_data, frame->nb_samples);
    if (made > 0) s->count += made;
    return made < 0 ? -1 : 0;
}

int am_sound_decode(am_sound *s, const char *path, const int16_t **samples) {
    AVFormatContext *format = NULL;
    s->count = 0;
    *samples = NULL;
    if (avformat_open_input(&format, path, NULL, NULL) < 0) return 0;
    int index = avformat_find_stream_info(format, NULL) < 0 ? -1 : av_find_best_stream(format, AVMEDIA_TYPE_AUDIO, -1, -1, NULL, 0);
    AVPacket *packet = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    if (index >= 0 && packet && frame && open_sound(s, format->streams[index]) == 0) {
        while (av_read_frame(format, packet) >= 0) {
            if (packet->stream_index == index && avcodec_send_packet(s->codec, packet) >= 0) {
                while (avcodec_receive_frame(s->codec, frame) >= 0) { append(s, frame); av_frame_unref(frame); }
            }
            av_packet_unref(packet);
        }
    }
    av_frame_free(&frame);
    av_packet_free(&packet);
    avformat_close_input(&format);
    *samples = s->samples;
    return s->count;
}

int am_sound_open(am_sound *s, const char *device, int latency) {
    if (s->output) return 0;
    pa_sample_spec spec = {.format = PA_SAMPLE_S16LE, .rate = SOUND_RATE, .channels = SOUND_CHANNELS};
    pa_buffer_attr attr;
    memset(&attr, 0xff, sizeof(attr)); // "as the server likes"
    attr.tlength = (uint32_t)pa_usec_to_bytes((pa_usec_t)latency * 1000, &spec);
    s->output = pa_simple_new(NULL, "AlkuGram", PA_STREAM_PLAYBACK, device && *device ? device : NULL, "Live stream", &spec, NULL, &attr, NULL);
    return s->output ? 0 : -1;
}

int am_sound_write(am_sound *s, const int16_t *samples, int count) {
    if (!s->output) return -1;
    return pa_simple_write(s->output, samples, (size_t)count * SOUND_CHANNELS * sizeof(int16_t), NULL) < 0 ? -1 : 0;
}

void am_sound_free(am_sound *s) {
    if (!s) return;
    close_codec(s);
    if (s->output) pa_simple_free(s->output);
    free(s->samples);
    free(s);
}
