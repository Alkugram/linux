// Files about to be sent: what they say about themselves, their picture, and a smaller JPEG (see include/alkumedia.h).
#include "alkumedia.h"
#include "scale.h"

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/opt.h>
#include <libavutil/display.h>
#include <libavutil/imgutils.h>
#include <libswscale/swscale.h>

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/// Quarter turns clockwise a display matrix asks for, 0 to 3; `flip` when it also mirrors.
static int turns(const int32_t *matrix) {
    double angle = av_display_rotation_get(matrix);
    if (isnan(angle)) return 0;
    int quarter = (int)lround(-angle / 90.0);
    return ((quarter % 4) + 4) % 4;
}

int am_stream_turns(const AVStream *stream);
int am_stream_turns(const AVStream *stream) {
#if LIBAVFORMAT_VERSION_MAJOR >= 61
    const AVPacketSideData *side = av_packet_side_data_get(stream->codecpar->coded_side_data, stream->codecpar->nb_coded_side_data, AV_PKT_DATA_DISPLAYMATRIX);
    return side && side->size >= 9 * sizeof(int32_t) ? turns((const int32_t *)side->data) : 0;
#else
    size_t size = 0;
    const uint8_t *side = av_stream_get_side_data(stream, AV_PKT_DATA_DISPLAYMATRIX, &size);
    return side && size >= 9 * sizeof(int32_t) ? turns((const int32_t *)side) : 0;
#endif
}

static void tag(char *out, size_t size, const AVFormatContext *format, const char *name) {
    const AVDictionaryEntry *entry = av_dict_get(format->metadata, name, NULL, 0);
    for (unsigned i = 0; !entry && i < format->nb_streams; i++) entry = av_dict_get(format->streams[i]->metadata, name, NULL, 0);
    if (!entry) return;
    snprintf(out, size, "%s", entry->value);
    // Never half a UTF-8 character.
    size_t length = strlen(out);
    if (length + 1 == size) {
        while (length > 0 && ((unsigned char)out[length - 1] & 0xC0) == 0x80) length--;
        if (length > 0) length--;
        out[length] = 0;
    }
}

static AVFormatContext *open_file(const char *path) {
    av_log_set_level(AV_LOG_QUIET);
    AVFormatContext *format = NULL;
    if (avformat_open_input(&format, path, NULL, NULL) < 0) return NULL;
    if (avformat_find_stream_info(format, NULL) < 0) { avformat_close_input(&format); return NULL; }
    return format;
}

/// The first decoded picture of a stream, or NULL.
static AVFrame *first_frame(AVFormatContext *format, int index) {
    AVStream *stream = format->streams[index];
    const AVCodec *codec = avcodec_find_decoder(stream->codecpar->codec_id);
    AVCodecContext *context = codec ? avcodec_alloc_context3(codec) : NULL;
    AVPacket *packet = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    int found = 0;
    if (context && avcodec_parameters_to_context(context, stream->codecpar) >= 0 && avcodec_open2(context, codec, NULL) >= 0) {
        for (int reads = 0; !found && reads < 2000;) {
            int r = av_read_frame(format, packet);
            if (r >= 0 && packet->stream_index != index) { av_packet_unref(packet); reads++; continue; }
            avcodec_send_packet(context, r >= 0 ? packet : NULL);
            if (r >= 0) av_packet_unref(packet);
            reads++;
            found = avcodec_receive_frame(context, frame) == 0;
            if (r < 0) break;
        }
    }
    avcodec_free_context(&context);
    av_packet_free(&packet);
    if (!found) av_frame_free(&frame);
    return frame;
}

int am_probe(const char *path, am_file_info *info) {
    memset(info, 0, sizeof *info);
    AVFormatContext *format = open_file(path);
    if (!format) return -1;
    for (unsigned i = 0; i < format->nb_streams; i++) {
        AVStream *stream = format->streams[i];
        if (stream->codecpar->codec_type == AVMEDIA_TYPE_AUDIO) info->has_audio = 1;
        if (stream->codecpar->codec_type != AVMEDIA_TYPE_VIDEO) continue;
        if (stream->disposition & AV_DISPOSITION_ATTACHED_PIC) { info->has_cover = 1; continue; }
        if (info->has_video || stream->codecpar->width <= 0) continue;
        info->has_video = 1;
        int turned = am_stream_turns(stream) & 1;
        info->width = turned ? stream->codecpar->height : stream->codecpar->width;
        info->height = turned ? stream->codecpar->width : stream->codecpar->height;
    }
    if (format->duration > 0) info->duration = (double)format->duration / AV_TIME_BASE;
    tag(info->title, sizeof info->title, format, "title");
    tag(info->performer, sizeof info->performer, format, "artist");
    if (!info->performer[0]) tag(info->performer, sizeof info->performer, format, "album_artist");
    avformat_close_input(&format);
    return 0;
}

uint8_t *am_picture(const char *path, int box, int *width, int *height, int *turned) {
    AVFormatContext *format = open_file(path);
    if (!format) return NULL;
    int index = av_find_best_stream(format, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    AVFrame *frame = index >= 0 ? first_frame(format, index) : NULL;
    uint8_t *out = NULL;
    if (frame && frame->width > 0 && frame->height > 0) {
        int quarter = am_stream_turns(format->streams[index]);
        const AVFrameSideData *side = av_frame_get_side_data(frame, AV_FRAME_DATA_DISPLAYMATRIX); // a photo's EXIF orientation
        if (!quarter && side && side->size >= 9 * sizeof(int32_t)) quarter = turns((const int32_t *)side->data);
        double scale = fmin(1, (double)box / (frame->width > frame->height ? frame->width : frame->height));
        int w = (int)fmax(1, round(frame->width * scale)), h = (int)fmax(1, round(frame->height * scale));
        struct SwsContext *sws = sws_getContext(frame->width, frame->height, frame->format, w, h, AV_PIX_FMT_BGRA, SWS_BICUBIC, NULL, NULL, NULL);
        uint8_t *flat = sws ? malloc((size_t)w * h * 4) : NULL;
        if (flat && scale_to_bgra(sws, (const uint8_t *const *)frame->data, frame->linesize, frame->height, flat, w, h) < 0) { free(flat); flat = NULL; }
        if (flat) {
            // Premultiplied, as Cairo wants it.
            for (size_t i = 0; i < (size_t)w * h; i++) {
                uint8_t *p = flat + i * 4;
                unsigned a = p[3];
                if (a != 255) for (int c = 0; c < 3; c++) p[c] = (uint8_t)((p[c] * a + 127) / 255);
            }
            if (turned) *turned = quarter != 0;
            if (quarter) {
                int ow = quarter & 1 ? h : w, oh = quarter & 1 ? w : h;
                uint32_t *from = (uint32_t *)flat, *to = malloc((size_t)w * h * 4);
                if (to) for (int y = 0; y < oh; y++) for (int x = 0; x < ow; x++) {
                    int sx = quarter == 1 ? y : quarter == 2 ? w - 1 - x : w - 1 - y;
                    int sy = quarter == 1 ? h - 1 - x : quarter == 2 ? h - 1 - y : x;
                    to[(size_t)y * ow + x] = from[(size_t)sy * w + sx];
                }
                free(flat);
                flat = (uint8_t *)to;
                w = ow; h = oh;
            }
            out = flat;
            *width = w; *height = h;
        }
        sws_freeContext(sws);
    }
    av_frame_free(&frame);
    avformat_close_input(&format);
    return out;
}

void am_free(void *pointer) { free(pointer); }

int am_write_jpeg(const char *path, const uint8_t *bgra, int width, int height, int quality) {
    const AVCodec *codec = avcodec_find_encoder(AV_CODEC_ID_MJPEG);
    AVCodecContext *context = codec ? avcodec_alloc_context3(codec) : NULL;
    AVFrame *frame = av_frame_alloc();
    AVPacket *packet = av_packet_alloc();
    struct SwsContext *sws = NULL;
    uint8_t *flat = malloc((size_t)width * height * 4);
    int result = -1;
    if (!context || !frame || !packet || !flat || width <= 0 || height <= 0) goto done;
    for (size_t i = 0; i < (size_t)width * height; i++) { // over white
        unsigned rest = 255 - bgra[i * 4 + 3];
        for (int c = 0; c < 3; c++) { unsigned v = bgra[i * 4 + c] + rest; flat[i * 4 + c] = v > 255 ? 255 : (uint8_t)v; }
        flat[i * 4 + 3] = 255;
    }
    context->width = width;
    context->height = height;
    context->time_base = (AVRational){1, 25};
    context->pix_fmt = AV_PIX_FMT_YUVJ420P;
    context->color_range = AVCOL_RANGE_JPEG;
    context->flags |= AV_CODEC_FLAG_QSCALE;
    // FFmpeg's scale is 2 (best) to 31.
    int q = 2 + (int)lround((100 - (quality < 1 ? 1 : quality > 100 ? 100 : quality)) * 29.0 / 99);
    context->global_quality = q * FF_QP2LAMBDA;
    if (avcodec_open2(context, codec, NULL) < 0) goto done;
    frame->format = context->pix_fmt;
    frame->width = width;
    frame->height = height;
    frame->color_range = AVCOL_RANGE_JPEG;
    frame->quality = context->global_quality;
    if (av_frame_get_buffer(frame, 0) < 0) goto done;
    sws = sws_getContext(width, height, AV_PIX_FMT_BGRA, width, height, context->pix_fmt, SWS_BICUBIC, NULL, NULL, NULL);
    if (!sws) goto done;
    if (scale_from_bgra(sws, flat, width, height, frame->data, frame->linesize) < 0) goto done;
    if (avcodec_send_frame(context, frame) < 0) goto done;
    avcodec_send_frame(context, NULL);
    if (avcodec_receive_packet(context, packet) < 0) goto done;
    FILE *file = fopen(path, "wb");
    if (file) {
        result = fwrite(packet->data, 1, (size_t)packet->size, file) == (size_t)packet->size ? 0 : -1;
        if (fclose(file) != 0) result = -1;
    }
done:
    free(flat);
    sws_freeContext(sws);
    av_packet_free(&packet);
    av_frame_free(&frame);
    avcodec_free_context(&context);
    return result;
}

int am_write_webp(const char *path, const uint8_t *bgra, int width, int height, int quality) {
    const AVCodec *codec = avcodec_find_encoder_by_name("libwebp");
    if (!codec) return -2;
    AVCodecContext *context = avcodec_alloc_context3(codec);
    AVFrame *frame = av_frame_alloc();
    AVPacket *packet = av_packet_alloc();
    int result = -1;
    if (!context || !frame || !packet || width <= 0 || height <= 0) goto done;
    context->width = width;
    context->height = height;
    context->time_base = (AVRational){1, 25};
    context->pix_fmt = AV_PIX_FMT_BGRA;
    av_opt_set_double(context->priv_data, "quality", quality < 1 ? 1 : quality > 100 ? 100 : quality, 0);
    if (avcodec_open2(context, codec, NULL) < 0) goto done;
    frame->format = context->pix_fmt;
    frame->width = width;
    frame->height = height;
    if (av_frame_get_buffer(frame, 0) < 0) goto done;
    for (int y = 0; y < height; y++) { // WebP's colours are not premultiplied
        const uint8_t *from = bgra + (size_t)y * width * 4;
        uint8_t *to = frame->data[0] + (ptrdiff_t)y * frame->linesize[0];
        for (int x = 0; x < width; x++, from += 4, to += 4) {
            unsigned a = from[3];
            for (int c = 0; c < 3; c++) { unsigned v = a ? (from[c] * 255u + a / 2) / a : 0; to[c] = v > 255 ? 255 : (uint8_t)v; }
            to[3] = (uint8_t)a;
        }
    }
    if (avcodec_send_frame(context, frame) < 0) goto done;
    avcodec_send_frame(context, NULL);
    if (avcodec_receive_packet(context, packet) < 0) goto done;
    FILE *file = fopen(path, "wb");
    if (file) {
        result = fwrite(packet->data, 1, (size_t)packet->size, file) == (size_t)packet->size ? 0 : -1;
        if (fclose(file) != 0) result = -1;
    }
done:
    av_packet_free(&packet);
    av_frame_free(&frame);
    avcodec_free_context(&context);
    return result;
}
