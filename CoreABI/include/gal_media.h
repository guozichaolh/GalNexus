#ifndef GAL_MEDIA_H
#define GAL_MEDIA_H

#include "gal_core_abi.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum gal_alpha_layout {
    GAL_ALPHA_NONE = 0,
    GAL_ALPHA_SIDE_BY_SIDE = 1,
    GAL_ALPHA_TOP_BOTTOM = 2
} gal_alpha_layout_t;

typedef struct gal_media_info {
    uint32_t width;
    uint32_t height;
    double fps;
    double duration_sec;
    uint32_t audio_sample_rate;
    uint32_t audio_channels;
    bool has_video;
    bool has_audio;
    gal_alpha_layout_t alpha_layout;
} gal_media_info_t;

typedef struct gal_media_decoder gal_media_decoder_t;

GAL_API gal_result_t gal_media_open(const char *file_path, gal_media_decoder_t **out_dec);
GAL_API gal_result_t gal_media_get_info(const gal_media_decoder_t *dec, gal_media_info_t *out_info);
GAL_API gal_result_t gal_media_read_video_rgba(
    gal_media_decoder_t *dec,
    uint8_t *out_rgba,
    size_t out_capacity,
    double *out_pts_sec,
    bool *out_eof
);
GAL_API gal_result_t gal_media_read_audio_pcm(
    gal_media_decoder_t *dec,
    float *out_interleaved_pcm,
    uint32_t max_frames,
    uint32_t *out_frames_read,
    bool *out_eof
);
GAL_API gal_result_t gal_media_seek(gal_media_decoder_t *dec, double seconds);
GAL_API void gal_media_close(gal_media_decoder_t **dec);

#ifdef __cplusplus
}
#endif

#endif /* GAL_MEDIA_H */
