#include "gal_media.h"

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>

#include <stdlib.h>
#include <string.h>

struct gal_media_decoder {
    AVFormatContext *fmt_ctx;
    int video_stream_idx;
    int audio_stream_idx;
    AVCodecContext *video_ctx;
    AVCodecContext *audio_ctx;
    struct SwsContext *sws_ctx;
    SwrContext *swr_ctx;
    AVFrame *v_frame;
    AVFrame *a_frame;
    AVPacket *pkt;
    gal_media_info_t info;
    bool eof_reached;

    float *audio_fifo;
    uint32_t audio_fifo_frames;
    uint32_t audio_fifo_cap;
};

static gal_result_t gal_media_open_codec(
    AVFormatContext *fmt_ctx,
    enum AVMediaType type,
    int *out_idx,
    AVCodecContext **out_ctx
) {
    int idx = av_find_best_stream(fmt_ctx, type, -1, -1, NULL, 0);
    if (idx < 0) {
        *out_idx = -1;
        *out_ctx = NULL;
        return GAL_ERR_CORE_NOT_FOUND;
    }
    const AVCodec *codec = avcodec_find_decoder(fmt_ctx->streams[idx]->codecpar->codec_id);
    if (!codec) {
        return GAL_ERR_UNSUPPORTED;
    }
    AVCodecContext *ctx = avcodec_alloc_context3(codec);
    if (!ctx) {
        return GAL_ERR_NO_MEMORY;
    }
    if (avcodec_parameters_to_context(ctx, fmt_ctx->streams[idx]->codecpar) < 0) {
        avcodec_free_context(&ctx);
        return GAL_ERR_IO;
    }
    if (avcodec_open2(ctx, codec, NULL) < 0) {
        avcodec_free_context(&ctx);
        return GAL_ERR_RUNTIME_FAULT;
    }
    *out_idx = idx;
    *out_ctx = ctx;
    return GAL_OK;
}

GAL_API gal_result_t gal_media_open(const char *file_path, gal_media_decoder_t **out_dec) {
    if (!file_path || file_path[0] == '\0' || !out_dec) {
        return GAL_ERR_INVALID_ARG;
    }
    *out_dec = NULL;

    gal_media_decoder_t *dec = (gal_media_decoder_t *)calloc(1, sizeof(gal_media_decoder_t));
    if (!dec) {
        return GAL_ERR_NO_MEMORY;
    }
    dec->video_stream_idx = -1;
    dec->audio_stream_idx = -1;

    if (avformat_open_input(&dec->fmt_ctx, file_path, NULL, NULL) < 0) {
        gal_media_close(&dec);
        return GAL_ERR_IO;
    }
    if (avformat_find_stream_info(dec->fmt_ctx, NULL) < 0) {
        gal_media_close(&dec);
        return GAL_ERR_IO;
    }

    if (gal_media_open_codec(dec->fmt_ctx, AVMEDIA_TYPE_VIDEO, &dec->video_stream_idx, &dec->video_ctx) == GAL_OK) {
        AVStream *vs = dec->fmt_ctx->streams[dec->video_stream_idx];
        dec->info.has_video = true;
        dec->info.width = (uint32_t)dec->video_ctx->width;
        dec->info.height = (uint32_t)dec->video_ctx->height;
        AVRational fr = av_guess_frame_rate(dec->fmt_ctx, vs, NULL);
        dec->info.fps = (fr.den > 0 && fr.num > 0) ? av_q2d(fr) : 30.0;
        if (dec->info.width > 0 && dec->info.height > 0) {
            dec->sws_ctx = sws_getContext(
                dec->video_ctx->width,
                dec->video_ctx->height,
                dec->video_ctx->pix_fmt,
                dec->video_ctx->width,
                dec->video_ctx->height,
                AV_PIX_FMT_RGBA,
                SWS_BILINEAR,
                NULL,
                NULL,
                NULL
            );
        }
    }

    if (gal_media_open_codec(dec->fmt_ctx, AVMEDIA_TYPE_AUDIO, &dec->audio_stream_idx, &dec->audio_ctx) == GAL_OK) {
        dec->info.has_audio = true;
        dec->info.audio_sample_rate = 44100u;
        dec->info.audio_channels = 2u;

        AVChannelLayout out_layout = AV_CHANNEL_LAYOUT_STEREO;
        AVChannelLayout in_layout;
        memset(&in_layout, 0, sizeof(in_layout));
        if (dec->audio_ctx->ch_layout.nb_channels > 0) {
            av_channel_layout_copy(&in_layout, &dec->audio_ctx->ch_layout);
        } else {
            av_channel_layout_default(&in_layout, 2);
        }
        int swr_rc = swr_alloc_set_opts2(
            &dec->swr_ctx,
            &out_layout,
            AV_SAMPLE_FMT_FLT,
            44100,
            &in_layout,
            dec->audio_ctx->sample_fmt,
            dec->audio_ctx->sample_rate > 0 ? dec->audio_ctx->sample_rate : 44100,
            0,
            NULL
        );
        av_channel_layout_uninit(&in_layout);
        av_channel_layout_uninit(&out_layout);
        if (swr_rc < 0 || !dec->swr_ctx || swr_init(dec->swr_ctx) < 0) {
            if (dec->swr_ctx) {
                swr_free(&dec->swr_ctx);
            }
            dec->info.has_audio = false;
        }
    }

    if (!dec->info.has_video && !dec->info.has_audio) {
        gal_media_close(&dec);
        return GAL_ERR_UNSUPPORTED;
    }

    if (dec->fmt_ctx->duration > 0) {
        dec->info.duration_sec = (double)dec->fmt_ctx->duration / (double)AV_TIME_BASE;
    }

    dec->v_frame = av_frame_alloc();
    dec->a_frame = av_frame_alloc();
    dec->pkt = av_packet_alloc();
    if (!dec->v_frame || !dec->a_frame || !dec->pkt) {
        gal_media_close(&dec);
        return GAL_ERR_NO_MEMORY;
    }

    *out_dec = dec;
    return GAL_OK;
}

GAL_API gal_result_t gal_media_get_info(const gal_media_decoder_t *dec, gal_media_info_t *out_info) {
    if (!dec || !out_info) {
        return GAL_ERR_INVALID_ARG;
    }
    *out_info = dec->info;
    return GAL_OK;
}

static void gal_media_push_audio_frame(gal_media_decoder_t *dec) {
    if (!dec->swr_ctx || !dec->a_frame) {
        return;
    }
    int max_out = swr_get_out_samples(dec->swr_ctx, dec->a_frame->nb_samples);
    if (max_out <= 0) {
        return;
    }
    uint32_t needed_frames = dec->audio_fifo_frames + (uint32_t)max_out;
    if (needed_frames > dec->audio_fifo_cap) {
        uint32_t new_cap = needed_frames * 2u;
        float *grown = (float *)realloc(dec->audio_fifo, (size_t)new_cap * 2u * sizeof(float));
        if (!grown) {
            return;
        }
        dec->audio_fifo = grown;
        dec->audio_fifo_cap = new_cap;
    }
    uint8_t *out_ptr = (uint8_t *)(dec->audio_fifo + (size_t)dec->audio_fifo_frames * 2u);
    int converted = swr_convert(
        dec->swr_ctx,
        &out_ptr,
        max_out,
        (const uint8_t **)dec->a_frame->extended_data,
        dec->a_frame->nb_samples
    );
    if (converted > 0) {
        dec->audio_fifo_frames += (uint32_t)converted;
    }
}

static gal_result_t gal_media_step_packet(gal_media_decoder_t *dec, bool *out_eof) {
    int read_rc = av_read_frame(dec->fmt_ctx, dec->pkt);
    if (read_rc == AVERROR_EOF) {
        dec->eof_reached = true;
        if (dec->video_ctx) avcodec_send_packet(dec->video_ctx, NULL);
        if (dec->audio_ctx) avcodec_send_packet(dec->audio_ctx, NULL);
        if (out_eof) *out_eof = true;
        return GAL_OK;
    }
    if (read_rc < 0) {
        return GAL_ERR_IO;
    }
    if (dec->pkt->stream_index == dec->video_stream_idx && dec->video_ctx) {
        avcodec_send_packet(dec->video_ctx, dec->pkt);
    } else if (dec->pkt->stream_index == dec->audio_stream_idx && dec->audio_ctx) {
        if (avcodec_send_packet(dec->audio_ctx, dec->pkt) == 0) {
            while (avcodec_receive_frame(dec->audio_ctx, dec->a_frame) == 0) {
                gal_media_push_audio_frame(dec);
                av_frame_unref(dec->a_frame);
            }
        }
    }
    av_packet_unref(dec->pkt);
    if (out_eof) *out_eof = false;
    return GAL_OK;
}

GAL_API gal_result_t gal_media_read_video_rgba(
    gal_media_decoder_t *dec,
    uint8_t *out_rgba,
    size_t out_capacity,
    double *out_pts_sec,
    bool *out_eof
) {
    if (!dec || !dec->video_ctx || !dec->sws_ctx || !out_rgba || !out_eof) {
        return GAL_ERR_INVALID_ARG;
    }
    *out_eof = false;
    size_t required = (size_t)dec->info.width * (size_t)dec->info.height * 4u;
    if (out_capacity < required) {
        return GAL_ERR_NO_MEMORY;
    }

    for (;;) {
        int rc = avcodec_receive_frame(dec->video_ctx, dec->v_frame);
        if (rc == 0) {
            uint8_t *dst_planes[4] = { out_rgba, NULL, NULL, NULL };
            int dst_linesizes[4] = { (int)(dec->info.width * 4u), 0, 0, 0 };
            sws_scale(
                dec->sws_ctx,
                (const uint8_t *const *)dec->v_frame->data,
                dec->v_frame->linesize,
                0,
                dec->video_ctx->height,
                dst_planes,
                dst_linesizes
            );
            if (out_pts_sec) {
                int64_t pts = dec->v_frame->best_effort_timestamp;
                if (pts == AV_NOPTS_VALUE) {
                    *out_pts_sec = 0.0;
                } else {
                    AVRational tb = dec->fmt_ctx->streams[dec->video_stream_idx]->time_base;
                    *out_pts_sec = (double)pts * av_q2d(tb);
                }
            }
            av_frame_unref(dec->v_frame);
            return GAL_OK;
        }
        if (rc == AVERROR_EOF || dec->eof_reached) {
            *out_eof = true;
            return GAL_OK;
        }
        if (rc != AVERROR(EAGAIN)) {
            return GAL_ERR_RUNTIME_FAULT;
        }
        bool pkt_eof = false;
        gal_result_t step = gal_media_step_packet(dec, &pkt_eof);
        if (step != GAL_OK) {
            return step;
        }
    }
}

GAL_API gal_result_t gal_media_read_audio_pcm(
    gal_media_decoder_t *dec,
    float *out_interleaved_pcm,
    uint32_t max_frames,
    uint32_t *out_frames_read,
    bool *out_eof
) {
    if (!dec || !out_interleaved_pcm || !out_frames_read || !out_eof) {
        return GAL_ERR_INVALID_ARG;
    }
    *out_frames_read = 0;
    *out_eof = false;
    if (!dec->info.has_audio) {
        *out_eof = true;
        return GAL_OK;
    }

    while (dec->audio_fifo_frames == 0 && !dec->eof_reached) {
        bool pkt_eof = false;
        gal_result_t step = gal_media_step_packet(dec, &pkt_eof);
        if (step != GAL_OK) {
            return step;
        }
        if (pkt_eof && dec->audio_ctx) {
            while (avcodec_receive_frame(dec->audio_ctx, dec->a_frame) == 0) {
                gal_media_push_audio_frame(dec);
                av_frame_unref(dec->a_frame);
            }
        }
    }

    if (dec->audio_fifo_frames == 0 && dec->eof_reached) {
        *out_eof = true;
        return GAL_OK;
    }

    uint32_t take = dec->audio_fifo_frames < max_frames ? dec->audio_fifo_frames : max_frames;
    memcpy(out_interleaved_pcm, dec->audio_fifo, (size_t)take * 2u * sizeof(float));
    uint32_t remain = dec->audio_fifo_frames - take;
    if (remain > 0) {
        memmove(dec->audio_fifo, dec->audio_fifo + (size_t)take * 2u, (size_t)remain * 2u * sizeof(float));
    }
    dec->audio_fifo_frames = remain;
    *out_frames_read = take;
    return GAL_OK;
}

GAL_API gal_result_t gal_media_seek(gal_media_decoder_t *dec, double seconds) {
    if (!dec || !dec->fmt_ctx) {
        return GAL_ERR_INVALID_ARG;
    }
    int64_t ts = (int64_t)(seconds * (double)AV_TIME_BASE);
    if (ts < 0) ts = 0;
    if (av_seek_frame(dec->fmt_ctx, -1, ts, AVSEEK_FLAG_BACKWARD) < 0) {
        return GAL_ERR_IO;
    }
    if (dec->video_ctx) avcodec_flush_buffers(dec->video_ctx);
    if (dec->audio_ctx) avcodec_flush_buffers(dec->audio_ctx);
    dec->audio_fifo_frames = 0;
    dec->eof_reached = false;
    return GAL_OK;
}

GAL_API void gal_media_close(gal_media_decoder_t **dec) {
    if (!dec || !*dec) {
        return;
    }
    gal_media_decoder_t *d = *dec;
    if (d->sws_ctx) sws_freeContext(d->sws_ctx);
    if (d->swr_ctx) swr_free(&d->swr_ctx);
    if (d->video_ctx) avcodec_free_context(&d->video_ctx);
    if (d->audio_ctx) avcodec_free_context(&d->audio_ctx);
    if (d->v_frame) av_frame_free(&d->v_frame);
    if (d->a_frame) av_frame_free(&d->a_frame);
    if (d->pkt) av_packet_free(&d->pkt);
    if (d->fmt_ctx) avformat_close_input(&d->fmt_ctx);
    free(d->audio_fifo);
    free(d);
    *dec = NULL;
}
