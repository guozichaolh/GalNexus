#ifndef GAL_SDL_HOST_H
#define GAL_SDL_HOST_H

#include "gal_core_abi.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef uint32_t (*gal_sdl_audio_pull_fn_t)(
    float *out_pcm,
    uint32_t frame_count,
    uint32_t sample_rate,
    uint32_t channels,
    void *userdata
);

GAL_API void gal_sdl_host_submit_frame(
    const void *pixels,
    uint32_t width,
    uint32_t height,
    uint32_t stride_bytes,
    gal_pixel_format_t format
);

GAL_API void gal_sdl_host_lock_frame(void);
GAL_API void gal_sdl_host_unlock_frame(void);
GAL_API bool gal_sdl_host_get_latest_frame(gal_video_surface_t *out_surface);

GAL_API void gal_sdl_host_set_audio_provider(gal_sdl_audio_pull_fn_t fn, void *userdata);
GAL_API uint32_t gal_sdl_host_pull_audio(
    float *out_pcm,
    uint32_t frame_count,
    uint32_t sample_rate,
    uint32_t channels
);

GAL_API void gal_sdl_host_reset(void);

#ifdef __cplusplus
}
#endif

#endif /* GAL_SDL_HOST_H */
