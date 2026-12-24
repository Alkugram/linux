// A video cut to a part of it, muted, turned, cropped, coloured and drawn on, as a new file (see include/alkumedia.h).
#include "scale.h"
#include "alkumedia.h"

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/audio_fifo.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>

#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// MARK: - One picture

static inline void color(const uint16_t *table, uint8_t *p) {
    // Between the eight colours around it; 32 steps a side.
    int low[3], part[3];
    for (int c = 0; c < 3; c++) {
        int v = p[c] * 32;
        low[c] = v / 255;
        if (low[c] > 31) low[c] = 31;
        part[c] = (v - low[c] * 255) * 256 / 255;
    }
    const uint16_t *at = table + ((low[2] * AM_COLORS + low[1]) * AM_COLORS + low[0]) * 3;
    const int g = AM_COLORS * 3, r = AM_COLORS * AM_COLORS * 3;
    for (int c = 0; c < 3; c++) {
        const uint16_t *q = at + c;
#define MIX(a, b, t) ((a) + (((int)(b) - (int)(a)) * (t) >> 8))
        int x0 = MIX(q[0], q[3], part[0]), x1 = MIX(q[g], q[g + 3], part[0]);
        int x2 = MIX(q[r], q[r + 3], part[0]), x3 = MIX(q[r + g], q[r + g + 3], part[0]);
        int y0 = MIX(x0, x1, part[1]), y1 = MIX(x2, x3, part[1]);
        p[c] = (uint8_t)(MIX(y0, y1, part[2]) >> 8);
#undef MIX
    }
}

void am_compose(const uint8_t *source, int w, int h, const am_compose_plan *plan, uint8_t *out) {
    // The result's pixel (x, y) comes from start + x * dx + y * dy of the source.
    int turned = plan->turns & 1, tw = turned ? h : w;
    // For 256 distances from the middle: what a colour is raised to, and the darkening after it.
    uint8_t (*vignette)[256] = NULL;
    if (plan->vignette > 0.005 && (vignette = malloc(256 * 256))) {
        for (int d = 0; d < 256; d++) {
            double v = d / 255.0 * 0.7, t = 1 / (1 - 0.62), s = v > 0.5 ? 1 - pow(2 - 2 * v, t) * 0.5 : pow(2 * v, t) * 0.5;
            double mag = s * plan->vignette * 0.645;
            for (int c = 0; c < 256; c++) vignette[d][c] = (uint8_t)lround(255 * pow(c / 255.0, 1 / (1 - mag)) * (1 - mag * mag));
        }
    }
    for (int y = 0; y < plan->height; y++) {
        uint8_t *o = out + (size_t)y * plan->width * 4;
        const uint8_t *over = plan->overlay ? plan->overlay + (size_t)y * plan->width * 4 : NULL;
        for (int x = 0; x < plan->width; x++, o += 4) {
            int tx = x + plan->x, ty = y + plan->y, sx, sy;
            if (plan->mirrored) tx = tw - 1 - tx;
            switch (plan->turns & 3) {
                case 1: sx = ty; sy = h - 1 - tx; break;
                case 2: sx = w - 1 - tx; sy = h - 1 - ty; break;
                case 3: sx = w - 1 - ty; sy = tx; break;
                default: sx = tx; sy = ty;
            }
            int outside = plan->under && (sx < 0 || sx >= w || sy < 0 || sy >= h);
            if (sx < 0) sx = 0; else if (sx >= w) sx = w - 1;
            if (sy < 0) sy = 0; else if (sy >= h) sy = h - 1;
            memcpy(o, outside ? plan->under + ((size_t)y * plan->width + x) * 4 : source + ((size_t)sy * w + sx) * 4, 4);
            if (plan->colors && !outside) color(plan->colors, o);
            if (vignette && !outside) {
                float u = (sx + 0.5f) / w - 0.5f, v = (sy + 0.5f) / h - 0.5f;
                const uint8_t *row = vignette[(int)fminf(255, sqrtf((u * u + v * v) * 2) * 255)];
                for (int c = 0; c < 3; c++) o[c] = row[o[c]];
            }
            if (over) {
                const uint8_t *p = over + x * 4;
                if (p[3]) for (int c = 0; c < 4; c++) { int v = p[c] + (o[c] * (255 - p[3]) + 127) / 255; o[c] = (uint8_t)(v > 255 ? 255 : v); }
            }
        }
    }
    free(vignette);
}

// MARK: - The file

/// A sound that is read: the video's own, or the one laid over it.
typedef struct {
    AVFormatContext *in;
    AVCodecContext *decoder;
    AVStream *from;
    SwrContext *swr;
    AVAudioFifo *fifo;
    double start;
    float volume;
    int64_t skip, left;
    int ended;
} voice;

typedef struct {
    AVFormatContext *out;
    AVCodecContext *video, *audio;
    AVStream *videoStream, *audioStream;
    voice voices[2];
    int count;
    AVFrame *frame, *sound, *part;
    AVPacket *packet, *written;
    int64_t heard;
} job;

static int write_frame(job *j, AVCodecContext *codec, AVStream *stream, AVFrame *frame) {
    int r = avcodec_send_frame(codec, frame);
    if (r < 0 && r != AVERROR_EOF) return r;
    while ((r = avcodec_receive_packet(codec, j->written)) >= 0) {
        av_packet_rescale_ts(j->written, codec->time_base, stream->time_base);
        j->written->stream_index = stream->index;
        if ((r = av_interleaved_write_frame(j->out, j->written)) < 0) return r;
    }
    return r == AVERROR(EAGAIN) || r == AVERROR_EOF ? 0 : r;
}

static AVCodecContext *open_h264(int width, int height, int rate, AVRational fps, int gop, int global) {
    static const char *names[] = { "libx264", "libopenh264" };
    for (int i = 0; i < 2; i++) {
        const AVCodec *encoder = avcodec_find_encoder_by_name(names[i]);
        AVCodecContext *c = encoder ? avcodec_alloc_context3(encoder) : NULL;
        if (!c) continue;
        c->width = width;
        c->height = height;
        c->pix_fmt = AV_PIX_FMT_YUV420P;
        c->time_base = (AVRational){ 1, 90000 };
        c->framerate = fps;
        c->bit_rate = rate;
        c->rc_max_rate = rate * 3 / 2;
        c->rc_buffer_size = rate * 2;
        c->gop_size = gop;
        c->color_range = AVCOL_RANGE_MPEG;
        c->colorspace = height >= 720 ? AVCOL_SPC_BT709 : AVCOL_SPC_SMPTE170M;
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

static AVStream *stream_for(AVFormatContext *format, AVCodecContext *codec) {
    AVStream *stream = avformat_new_stream(format, NULL);
    if (!stream || avcodec_parameters_from_context(stream->codecpar, codec) < 0) return NULL;
    stream->time_base = codec->time_base;
    return stream;
}

static void close_voice(voice *v) {
    avcodec_free_context(&v->decoder);
    swr_free(&v->swr);
    if (v->fifo) av_audio_fifo_free(v->fifo);
    if (v->in) avformat_close_input(&v->in);
    memset(v, 0, sizeof *v);
}

/// Opens a file's sound from `start` on, for `length` seconds; 0 when it has none to take.
static int open_voice(job *j, const char *path, double start, double length, double volume) {
    voice *v = &j->voices[j->count];
    const AVCodec *codec = NULL;
    if (avformat_open_input(&v->in, path, NULL, NULL) < 0 || avformat_find_stream_info(v->in, NULL) < 0) return close_voice(v), 0;
    int index = av_find_best_stream(v->in, AVMEDIA_TYPE_AUDIO, -1, -1, &codec, 0);
    if (index < 0 || !codec) return close_voice(v), 0;
    for (unsigned i = 0; i < v->in->nb_streams; i++) if ((int)i != index) v->in->streams[i]->discard = AVDISCARD_ALL;
    v->from = v->in->streams[index];
    v->decoder = avcodec_alloc_context3(codec);
    if (avcodec_parameters_to_context(v->decoder, v->from->codecpar) < 0 || avcodec_open2(v->decoder, codec, NULL) < 0) return close_voice(v), 0;
    double origin = v->from->start_time == AV_NOPTS_VALUE ? 0 : v->from->start_time * av_q2d(v->from->time_base);
    av_seek_frame(v->in, index, (int64_t)((start + origin) / av_q2d(v->from->time_base)), AVSEEK_FLAG_BACKWARD);
    avcodec_flush_buffers(v->decoder);
    v->start = start;
    v->volume = (float)volume;
    v->skip = -1;
    v->left = (int64_t)(length * 48000);
    j->count++;
    return 1;
}

/// Opens the encoder for the voices there are; 0 when there are none.
static int open_sound(job *j, const am_edit *e, int global) {
    if (!j->count) return 0;
    const AVCodec *aac = avcodec_find_encoder(AV_CODEC_ID_AAC);
    if (!aac) return -1;
    int channels = 1;
    for (int i = 0; i < j->count; i++) if (j->voices[i].decoder->ch_layout.nb_channels != 1) channels = 2;
    j->audio = avcodec_alloc_context3(aac);
    j->audio->sample_rate = 48000;
    j->audio->sample_fmt = AV_SAMPLE_FMT_FLTP;
    av_channel_layout_default(&j->audio->ch_layout, e->audioChannels == 1 ? 1 : channels);
    j->audio->bit_rate = e->audioRate;
    j->audio->time_base = (AVRational){ 1, 48000 };
    if (global) j->audio->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
    if (avcodec_open2(j->audio, aac, NULL) < 0) return -1;
    for (int i = 0; i < j->count; i++) {
        voice *v = &j->voices[i];
        AVChannelLayout from = { 0 };
        if (v->decoder->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC) av_channel_layout_default(&from, v->decoder->ch_layout.nb_channels);
        else av_channel_layout_copy(&from, &v->decoder->ch_layout);
        int r = swr_alloc_set_opts2(&v->swr, &j->audio->ch_layout, AV_SAMPLE_FMT_FLTP, 48000, &from, v->decoder->sample_fmt, v->decoder->sample_rate, 0, NULL);
        av_channel_layout_uninit(&from);
        if (r < 0 || swr_init(v->swr) < 0) return -1;
        v->fifo = av_audio_fifo_alloc(AV_SAMPLE_FMT_FLTP, j->audio->ch_layout.nb_channels, 4096);
        if (!v->fifo) return -1;
    }
    j->audioStream = stream_for(j->out, j->audio);
    return j->audioStream ? 1 : -1;
}

/// Puts `count` samples into the queue, less what lies before the start or after the end.
static int queue(voice *v, int channels, uint8_t **data, int count) {
    int from = 0;
    if (v->skip > 0) { from = (int)(v->skip < count ? v->skip : count); v->skip -= from; }
    int n = count - from;
    if (n > v->left) n = (int)v->left;
    if (n <= 0) return 0;
    uint8_t *planes[8] = { 0 };
    for (int c = 0; c < channels && c < 8; c++) planes[c] = data[c] + from * 4;
    v->left -= n;
    return av_audio_fifo_write(v->fifo, (void **)planes, n) < n ? -1 : 0;
}

/// Decodes until `size` samples wait, or the sound is over.
static int fill(job *j, voice *v, int size) {
    int channels = j->audio->ch_layout.nb_channels;
    while (av_audio_fifo_size(v->fifo) < size && !v->ended && v->left > 0) {
        int r = avcodec_receive_frame(v->decoder, j->frame);
        if (r == AVERROR(EAGAIN)) {
            if (av_read_frame(v->in, j->packet) < 0) { avcodec_send_packet(v->decoder, NULL); continue; }
            if (j->packet->stream_index == v->from->index) avcodec_send_packet(v->decoder, j->packet);
            av_packet_unref(j->packet);
            continue;
        }
        if (r < 0) { v->ended = 1; break; }
        if (v->skip < 0) {
            // Where the first decoded sound is, against the start.
            double tb = av_q2d(v->from->time_base), origin = v->from->start_time == AV_NOPTS_VALUE ? 0 : v->from->start_time * tb;
            double at = j->frame->best_effort_timestamp == AV_NOPTS_VALUE ? v->start : j->frame->best_effort_timestamp * tb - origin;
            v->skip = at < v->start ? (int64_t)((v->start - at) * 48000) : 0;
            if (at > v->start + 0.01) {
                // Silence first: the sound begins later than the picture.
                int gap = (int)fmin((at - v->start) * 48000, (double)v->left);
                uint8_t **quiet = NULL;
                if (av_samples_alloc_array_and_samples(&quiet, NULL, channels, gap, AV_SAMPLE_FMT_FLTP, 0) >= 0) {
                    av_samples_set_silence(quiet, 0, gap, channels, AV_SAMPLE_FMT_FLTP);
                    queue(v, channels, quiet, gap);
                    av_freep(&quiet[0]);
                    av_freep(&quiet);
                }
            }
        }
        int room = swr_get_out_samples(v->swr, j->frame->nb_samples);
        uint8_t **data = NULL;
        if (av_samples_alloc_array_and_samples(&data, NULL, channels, room, AV_SAMPLE_FMT_FLTP, 0) < 0) return -1;
        int n = swr_convert(v->swr, data, room, (const uint8_t **)j->frame->extended_data, j->frame->nb_samples);
        av_frame_unref(j->frame);
        int bad = n < 0 || queue(v, channels, data, n) < 0;
        av_freep(&data[0]);
        av_freep(&data);
        if (bad) return -1;
    }
    return 0;
}

static int sound_frame(job *j, AVFrame *frame, int samples) {
    av_frame_unref(frame);
    frame->nb_samples = samples;
    frame->format = AV_SAMPLE_FMT_FLTP;
    frame->sample_rate = 48000;
    av_channel_layout_copy(&frame->ch_layout, &j->audio->ch_layout);
    return av_frame_get_buffer(frame, 0);
}

/// Decodes, mixes and encodes sound up to `seconds` of the new file.
static int sound_until(job *j, double seconds) {
    if (!j->audio) return 0;
    int size = j->audio->frame_size, channels = j->audio->ch_layout.nb_channels;
    while (j->heard < (int64_t)(seconds * 48000)) {
        int n = 0;
        for (int i = 0; i < j->count; i++) {
            if (fill(j, &j->voices[i], size) < 0) return -1;
            int have = av_audio_fifo_size(j->voices[i].fifo);
            if (have > n) n = have;
        }
        if (n > size) n = size;
        if (n == 0) return 0;
        if (sound_frame(j, j->sound, n) < 0) return -1;
        av_samples_set_silence(j->sound->extended_data, 0, n, channels, AV_SAMPLE_FMT_FLTP);
        for (int i = 0; i < j->count; i++) {
            voice *v = &j->voices[i];
            int have = av_audio_fifo_size(v->fifo);
            if (have > n) have = n;
            if (have == 0) continue;
            if (sound_frame(j, j->part, have) < 0 || av_audio_fifo_read(v->fifo, (void **)j->part->extended_data, have) < have) return -1;
            for (int c = 0; c < channels; c++) {
                float *to = (float *)j->sound->extended_data[c];
                const float *from = (const float *)j->part->extended_data[c];
                for (int k = 0; k < have; k++) to[k] += from[k] * v->volume;
            }
        }
        if (j->count > 1 || j->voices[0].volume > 1) {
            for (int c = 0; c < channels; c++) {
                float *to = (float *)j->sound->extended_data[c];
                for (int k = 0; k < n; k++) to[k] = to[k] > 1 ? 1 : to[k] < -1 ? -1 : to[k];
            }
        }
        j->sound->pts = j->heard;
        j->heard += n;
        if (write_frame(j, j->audio, j->audioStream, j->sound) < 0) return -1;
    }
    return 0;
}

static int copy_pictures(const char *in, const char *out, int (*progress)(void *, double), void *user) {
    AVFormatContext *from = NULL, *to = NULL;
    AVPacket *packet = av_packet_alloc();
    int result = -1, opened = 0;
    if (avformat_open_input(&from, in, NULL, NULL) < 0 || avformat_find_stream_info(from, NULL) < 0) goto end;
    int index = av_find_best_stream(from, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    if (index < 0 || avformat_alloc_output_context2(&to, NULL, "mp4", out) < 0) goto end;
    AVStream *source = from->streams[index], *stream = avformat_new_stream(to, NULL);
    // The parameters carry the display matrix of a turned video.
    if (!stream || avcodec_parameters_copy(stream->codecpar, source->codecpar) < 0) goto end;
    stream->codecpar->codec_tag = 0;
    stream->time_base = source->time_base;
#if LIBAVFORMAT_VERSION_MAJOR < 61
    size_t size = 0;
    const uint8_t *matrix = av_stream_get_side_data(source, AV_PKT_DATA_DISPLAYMATRIX, &size);
    uint8_t *copy = matrix ? av_stream_new_side_data(stream, AV_PKT_DATA_DISPLAYMATRIX, size) : NULL;
    if (copy) memcpy(copy, matrix, size);
#endif
    if (avio_open(&to->pb, out, AVIO_FLAG_WRITE) < 0) goto end;
    opened = 1;
    AVDictionary *options = NULL;
    av_dict_set(&options, "movflags", "+faststart", 0);
    int r = avformat_write_header(to, &options);
    av_dict_free(&options);
    if (r < 0) goto end;
    double length = from->duration > 0 ? (double)from->duration / AV_TIME_BASE : 0;
    while (av_read_frame(from, packet) >= 0) {
        if (packet->stream_index == index) {
            if (progress && length > 0 && packet->pts != AV_NOPTS_VALUE && progress(user, fmin(1, packet->pts * av_q2d(source->time_base) / length))) goto end;
            av_packet_rescale_ts(packet, source->time_base, stream->time_base);
            packet->stream_index = 0;
            packet->pos = -1;
            if (av_interleaved_write_frame(to, packet) < 0) goto end;
        }
        av_packet_unref(packet);
    }
    result = av_write_trailer(to) < 0 ? -1 : 0;
end:
    av_packet_free(&packet);
    if (opened && avio_closep(&to->pb) < 0) result = -1;
    if (opened && result) unlink(out);
    if (to) avformat_free_context(to);
    avformat_close_input(&from);
    return result;
}

int am_edit_video(const char *in, const char *out, const am_edit *e, int (*progress)(void *, double), void *user) {
    if (e->copy) return copy_pictures(in, out, progress, user);
    const am_compose_plan *plan = &e->plan;
    int w = plan->width, h = plan->height, result = -1, header = 0, opened = 0;
    if (e->end - e->start <= 0 || w < 2 || h < 2 || (w | h) & 1 || e->decodeWidth < 1 || e->decodeHeight < 1) return -1;
    am_decoder *decoder = am_decoder_open(in);
    if (!decoder) return -1;
    job j = { 0 };
    struct SwsContext *scale = NULL;
    AVFrame *picture = av_frame_alloc();
    uint8_t *source = malloc((size_t)e->decodeWidth * e->decodeHeight * 4), *made = malloc((size_t)w * h * 4);
    j.frame = av_frame_alloc();
    j.sound = av_frame_alloc();
    j.part = av_frame_alloc();
    j.packet = av_packet_alloc();
    j.written = av_packet_alloc();
    double fps = 0;
    am_decoder_info(decoder, NULL, NULL, NULL, &fps);
    if (fps < 1 || fps > 60) fps = 30;
    if (e->still) fps = 15;
    if (!source || !made || !picture || avformat_alloc_output_context2(&j.out, NULL, "mp4", out) < 0) goto end;
    int global = j.out->oformat->flags & AVFMT_GLOBALHEADER;
    j.video = open_h264(w, h, e->videoRate, av_d2q(fps, 1001000), e->keyframes > 0 ? (int)lround(fmax(1, fps * e->keyframes)) : 60, global);
    if (!j.video || !(j.videoStream = stream_for(j.out, j.video))) goto end;
    double length = e->end - e->start;
    // Asked for, so it has to be there.
    if (e->sound && !open_voice(&j, e->sound, e->soundStart, length, e->soundVolume)) goto end;
    if (!e->mute && !e->still && (!e->sound || e->ownVolume > 0)) open_voice(&j, in, e->start, length, e->sound ? e->ownVolume : 1);
    if (open_sound(&j, e, global) < 0) goto end;
    if (avio_open(&j.out->pb, out, AVIO_FLAG_WRITE) < 0) goto end;
    opened = 1;
    AVDictionary *options = NULL;
    av_dict_set(&options, "movflags", e->fragmented ? "+frag_keyframe+empty_moov+default_base_moof" : "+faststart", 0);
    int r = avformat_write_header(j.out, &options);
    av_dict_free(&options);
    if (r < 0) goto end;
    header = 1;
    scale = sws_getContext(w, h, AV_PIX_FMT_BGRA, w, h, AV_PIX_FMT_YUV420P, SWS_BILINEAR, NULL, NULL, NULL);
    if (!scale) goto end;
    sws_setColorspaceDetails(scale, sws_getCoefficients(SWS_CS_DEFAULT), 1, sws_getCoefficients(h >= 720 ? SWS_CS_ITU709 : SWS_CS_ITU601), 0, 0, 1 << 16, 1 << 16);
    if (e->start > 0) am_decoder_seek(decoder, e->start);
    int64_t last = -1, shown = 0;
    for (;;) {
        double t = e->still && last >= 0 ? (double)++shown / fps : am_decoder_next(decoder, e->decodeWidth, e->decodeHeight, source);
        if (e->still && last < 0 && t >= 0) t = 0;
        if (t < 0 || t >= e->end - 0.0005) break;
        int64_t pts = last < 0 ? 0 : llround(fmax(0, t - e->start) * 90000);
        if (last >= 0 && pts <= last) continue;
        // Nothing above 60 pictures a second.
        if (last >= 0 && pts - last < 90000 / 61) continue;
        if (!e->still || last < 0) am_compose(source, e->decodeWidth, e->decodeHeight, plan, made);
        av_frame_unref(picture);
        picture->format = AV_PIX_FMT_YUV420P;
        picture->width = w;
        picture->height = h;
        picture->colorspace = j.video->colorspace;
        picture->color_range = AVCOL_RANGE_MPEG;
        if (av_frame_get_buffer(picture, 0) < 0) goto end;
        if (scale_from_bgra(scale, made, w, h, picture->data, picture->linesize) < 0) goto end;
        picture->pts = last = pts;
        if (write_frame(&j, j.video, j.videoStream, picture) < 0) goto end;
        if (sound_until(&j, pts / 90000.0 + 0.1) < 0) goto end;
        if (progress && progress(user, fmin(1, (t - e->start) / (e->end - e->start)))) goto end;
    }
    if (last < 0) goto end;
    if (sound_until(&j, e->end - e->start + 1) < 0) goto end;
    if (write_frame(&j, j.video, j.videoStream, NULL) < 0) goto end;
    if (j.audio && write_frame(&j, j.audio, j.audioStream, NULL) < 0) goto end;
    result = av_write_trailer(j.out) < 0 ? -1 : 0;
end:
    (void)header;
    if (opened && avio_closep(&j.out->pb) < 0) result = -1;
    if (opened && result) unlink(out);
    am_decoder_close(decoder);
    avcodec_free_context(&j.video);
    avcodec_free_context(&j.audio);
    for (int i = 0; i < 2; i++) close_voice(&j.voices[i]);
    if (j.out) avformat_free_context(j.out);
    av_frame_free(&picture);
    av_frame_free(&j.frame);
    av_frame_free(&j.sound);
    av_frame_free(&j.part);
    av_packet_free(&j.packet);
    av_packet_free(&j.written);
    sws_freeContext(scale);
    free(source);
    free(made);
    return result;
}
