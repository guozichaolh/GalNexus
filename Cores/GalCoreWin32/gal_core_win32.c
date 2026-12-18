#include "gal_core_abi.h"
#include "gal_jit_probe.h"
#include "gal_media.h"
#include "gal_mmap.h"
#include "gal_native_cores.h"
#include "gal_win32_bridge.h"

#include <ft2build.h>
#include FT_FREETYPE_H

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* ========================================================================= */
/* Internal C Helpers Bridged into Rust (Hidden & Localized in Archive)      */
/* ========================================================================= */

int gal_win32_c_mmap_open(
    const char *path,
    const uint8_t **out_data,
    size_t *out_size,
    uintptr_t *out_handle
) {
    if (!path || !out_data || !out_size || !out_handle) {
        return -1;
    }
    *out_data = NULL;
    *out_size = 0;
    *out_handle = 0;
    gal_mmap_region_t *region = (gal_mmap_region_t *)calloc(1, sizeof(gal_mmap_region_t));
    if (!region) {
        return -1;
    }
    if (gal_mmap_open_readonly(path, region) != GAL_OK || !region->is_mapped || !region->data) {
        free(region);
        return -1;
    }
    *out_data = region->data;
    *out_size = region->size;
    *out_handle = (uintptr_t)region;
    return 0;
}

void gal_win32_c_mmap_close(uintptr_t handle) {
    if (!handle) {
        return;
    }
    gal_mmap_region_t *region = (gal_mmap_region_t *)handle;
    gal_mmap_close(region);
    free(region);
}

void *gal_win32_c_media_open(
    const char *path,
    uint32_t *out_w,
    uint32_t *out_h,
    uint32_t *out_rate,
    uint32_t *out_ch,
    int32_t *out_has_video,
    int32_t *out_has_audio
) {
    if (!path) {
        return NULL;
    }
    gal_media_decoder_t *dec = NULL;
    if (gal_media_open(path, &dec) != GAL_OK || !dec) {
        return NULL;
    }
    gal_media_info_t info;
    memset(&info, 0, sizeof(info));
    if (gal_media_get_info(dec, &info) == GAL_OK) {
        if (out_w) *out_w = info.width;
        if (out_h) *out_h = info.height;
        if (out_rate) *out_rate = info.audio_sample_rate;
        if (out_ch) *out_ch = info.audio_channels;
        if (out_has_video) *out_has_video = info.has_video ? 1 : 0;
        if (out_has_audio) *out_has_audio = info.has_audio ? 1 : 0;
    }
    return dec;
}

int gal_win32_c_media_read_video(
    void *dec,
    uint8_t *out_rgba,
    size_t out_cap,
    double *out_pts,
    int32_t *out_eof
) {
    if (!dec || !out_rgba) {
        return -1;
    }
    bool eof = false;
    gal_result_t rc = gal_media_read_video_rgba((gal_media_decoder_t *)dec, out_rgba, out_cap, out_pts, &eof);
    if (out_eof) *out_eof = eof ? 1 : 0;
    return rc == GAL_OK ? 0 : -1;
}

int gal_win32_c_media_read_audio(
    void *dec,
    float *out_pcm,
    uint32_t max_frames,
    uint32_t *out_frames,
    int32_t *out_eof
) {
    if (!dec || !out_pcm) {
        return -1;
    }
    bool eof = false;
    uint32_t got = 0;
    gal_result_t rc = gal_media_read_audio_pcm((gal_media_decoder_t *)dec, out_pcm, max_frames, &got, &eof);
    if (out_frames) *out_frames = got;
    if (out_eof) *out_eof = eof ? 1 : 0;
    return rc == GAL_OK ? 0 : -1;
}

void gal_win32_c_media_seek(void *dec, double sec) {
    if (dec) {
        gal_media_seek((gal_media_decoder_t *)dec, sec);
    }
}

void gal_win32_c_media_close(void *dec) {
    if (dec) {
        gal_media_decoder_t *ptr = (gal_media_decoder_t *)dec;
        gal_media_close(&ptr);
    }
}

typedef struct gal_win32_ft_ctx {
    FT_Library lib;
    FT_Face face;
} gal_win32_ft_ctx_t;

void *gal_win32_c_ft_open(const char *font_path) {
    if (!font_path || font_path[0] == '\0') {
        return NULL;
    }
    gal_win32_ft_ctx_t *ctx = (gal_win32_ft_ctx_t *)calloc(1, sizeof(gal_win32_ft_ctx_t));
    if (!ctx) {
        return NULL;
    }
    if (FT_Init_FreeType(&ctx->lib) != 0) {
        free(ctx);
        return NULL;
    }
    if (FT_New_Face(ctx->lib, font_path, 0, &ctx->face) != 0) {
        FT_Done_FreeType(ctx->lib);
        free(ctx);
        return NULL;
    }
    FT_Select_Charmap(ctx->face, FT_ENCODING_UNICODE);
    return ctx;
}

static uint32_t utf8_next_codepoint(const char **p) {
    const uint8_t *s = (const uint8_t *)(*p);
    if (!s || *s == 0) {
        return 0;
    }
    uint8_t c0 = s[0];
    if (c0 < 0x80) {
        *p = (const char *)(s + 1);
        return c0;
    }
    if ((c0 & 0xE0) == 0xC0 && s[1]) {
        uint32_t cp = ((uint32_t)(c0 & 0x1F) << 6) | (uint32_t)(s[1] & 0x3F);
        *p = (const char *)(s + 2);
        return cp;
    }
    if ((c0 & 0xF0) == 0xE0 && s[1] && s[2]) {
        uint32_t cp = ((uint32_t)(c0 & 0x0F) << 12) | ((uint32_t)(s[1] & 0x3F) << 6) | (uint32_t)(s[2] & 0x3F);
        *p = (const char *)(s + 3);
        return cp;
    }
    if ((c0 & 0xF8) == 0xF0 && s[1] && s[2] && s[3]) {
        uint32_t cp = ((uint32_t)(c0 & 0x07) << 18) | ((uint32_t)(s[1] & 0x3F) << 12) | ((uint32_t)(s[2] & 0x3F) << 6) | (uint32_t)(s[3] & 0x3F);
        *p = (const char *)(s + 4);
        return cp;
    }
    *p = (const char *)(s + 1);
    return 0xFFFD;
}

int32_t gal_win32_c_ft_raster_utf8(
    void *ctx_ptr,
    const char *utf8_text,
    uint32_t font_px,
    uint8_t *rgba_buf,
    uint32_t width,
    uint32_t height,
    int32_t x,
    int32_t y,
    uint8_t r,
    uint8_t g,
    uint8_t b,
    uint8_t a
) {
    gal_win32_ft_ctx_t *ctx = (gal_win32_ft_ctx_t *)ctx_ptr;
    if (!ctx || !ctx->face || !utf8_text || !rgba_buf || width == 0 || height == 0) {
        return -1;
    }
    uint32_t px = font_px > 4 ? font_px : 16;
    FT_Set_Pixel_Sizes(ctx->face, 0, px);

    int32_t pen_x = x;
    int32_t baseline_y = y + (int32_t)((px * 4) / 5);
    const char *cursor = utf8_text;
    uint32_t cp = 0;

    while ((cp = utf8_next_codepoint(&cursor)) != 0) {
        if (cp == '\n') {
            pen_x = x;
            baseline_y += (int32_t)(px + 4);
            continue;
        }
        if (FT_Load_Char(ctx->face, cp, FT_LOAD_RENDER) != 0) {
            pen_x += (int32_t)(px / 2);
            continue;
        }
        FT_GlyphSlot slot = ctx->face->glyph;
        FT_Bitmap *bmp = &slot->bitmap;
        int32_t gx0 = pen_x + slot->bitmap_left;
        int32_t gy0 = baseline_y - slot->bitmap_top;

        for (uint32_t row = 0; row < bmp->rows; ++row) {
            int32_t py = gy0 + (int32_t)row;
            if (py < 0 || py >= (int32_t)height) {
                continue;
            }
            for (uint32_t col = 0; col < bmp->width; ++col) {
                int32_t px_x = gx0 + (int32_t)col;
                if (px_x < 0 || px_x >= (int32_t)width) {
                    continue;
                }
                uint8_t cov = bmp->buffer[row * (uint32_t)bmp->pitch + col];
                if (cov == 0) {
                    continue;
                }
                uint32_t alpha = ((uint32_t)cov * (uint32_t)a) / 255u;
                uint32_t inv = 255u - alpha;
                size_t idx = ((size_t)py * (size_t)width + (size_t)px_x) * 4u;
                rgba_buf[idx + 0] = (uint8_t)((rgba_buf[idx + 0] * inv + r * alpha) / 255u);
                rgba_buf[idx + 1] = (uint8_t)((rgba_buf[idx + 1] * inv + g * alpha) / 255u);
                rgba_buf[idx + 2] = (uint8_t)((rgba_buf[idx + 2] * inv + b * alpha) / 255u);
                rgba_buf[idx + 3] = 0xFFu;
            }
        }
        pen_x += (int32_t)(slot->advance.x >> 6);
    }
    return 0;
}

void gal_win32_c_ft_close(void *ctx_ptr) {
    gal_win32_ft_ctx_t *ctx = (gal_win32_ft_ctx_t *)ctx_ptr;
    if (!ctx) {
        return;
    }
    if (ctx->face) {
        FT_Done_Face(ctx->face);
    }
    if (ctx->lib) {
        FT_Done_FreeType(ctx->lib);
    }
    free(ctx);
}

/* ========================================================================= */
/* Rust Core FFI Declarations                                                */
/* ========================================================================= */

typedef struct GalWin32Handle GalWin32Handle;
typedef void (*gal_win32_text_cb_t)(const char *speaker, const char *utf8_text, void *userdata);
typedef void (*gal_win32_log_cb_t)(int level, const char *msg, void *userdata);

extern GalWin32Handle *gal_win32_rs_create(
    const char *default_encoding,
    const char *save_dir,
    const char *font_dir,
    gal_win32_log_cb_t log_cb,
    gal_win32_text_cb_t text_cb,
    void *userdata
);
extern int gal_win32_rs_load(
    GalWin32Handle *ptr,
    const char *game_root,
    const char *entry_file,
    const char *encoding_override,
    const char *custom_font_path,
    uint32_t viewport_width,
    uint32_t viewport_height
);
extern int gal_win32_rs_step(GalWin32Handle *ptr, uint64_t delta_ms);
extern int gal_win32_rs_pointer(GalWin32Handle *ptr, int ev_type, float nx, float ny, uint32_t button_id);
extern int gal_win32_rs_action(GalWin32Handle *ptr, int action);
extern int gal_win32_rs_key(GalWin32Handle *ptr, int is_down, uint32_t key_code);
extern int gal_win32_rs_get_frame(
    GalWin32Handle *ptr,
    const void **out_pixels,
    uint32_t *out_w,
    uint32_t *out_h,
    uint32_t *out_stride,
    bool *out_dirty
);
extern uint32_t gal_win32_rs_audio(
    GalWin32Handle *ptr,
    float *out_pcm,
    uint32_t frame_count,
    uint32_t sample_rate,
    uint32_t channels
);
extern void gal_win32_rs_notify_jit(
    GalWin32Handle *ptr,
    bool jit_available,
    bool jit_enabled,
    uint32_t cache_limit_mb
);
extern void gal_win32_rs_set_text_hook(GalWin32Handle *ptr, bool enabled);
extern void gal_win32_rs_set_encoding(GalWin32Handle *ptr, const char *encoding);
extern const char *gal_win32_rs_last_error(const GalWin32Handle *ptr);
extern void gal_win32_rs_destroy(GalWin32Handle *ptr);
extern bool gal_win32_rs_load_krkr_plugin(
    const char *game_root,
    const char *dll_path,
    const char *plugin_name,
    bool *out_loaded,
    bool *out_v2link_ok,
    int32_t *out_hr,
    uint32_t *out_exports,
    uint32_t *out_queries,
    char *out_diag,
    size_t out_diag_cap
);
extern void gal_win32_rs_reset_krkr_plugins(void);

/* ========================================================================= */
/* GalCoreABI C99 VTable Bridge                                              */
/* ========================================================================= */

typedef struct gal_win32_wrapper {
    gal_core_init_config_t config;
    GalWin32Handle *rust_handle;
} gal_win32_wrapper_t;

static void win32_log_trampoline(int level, const char *msg, void *userdata) {
    gal_win32_wrapper_t *w = (gal_win32_wrapper_t *)userdata;
    if (!w || !w->config.log_cb || !msg) return;
    gal_log_level_t lvl = GAL_LOG_INFO;
    if (level <= 0) lvl = GAL_LOG_DEBUG;
    else if (level == 2) lvl = GAL_LOG_WARN;
    else if (level >= 3) lvl = GAL_LOG_ERROR;
    w->config.log_cb(lvl, "galnexus.win32", msg, w->config.host_userdata);
}

static void win32_text_trampoline(const char *speaker, const char *utf8_text, void *userdata) {
    gal_win32_wrapper_t *w = (gal_win32_wrapper_t *)userdata;
    if (!w || !w->config.text_hook_cb || !utf8_text || utf8_text[0] == '\0') return;
    w->config.text_hook_cb(speaker ? speaker : "", utf8_text, w->config.host_userdata);
}

static gal_result_t win32_init(const gal_core_init_config_t *config, void **out_ctx) {
    if (!config || !out_ctx) return GAL_ERR_INVALID_ARG;
    if ((config->abi_version & 0xFFFF0000u) != (GAL_CORE_ABI_VERSION & 0xFFFF0000u)) {
        return GAL_ERR_ABI_MISMATCH;
    }
    gal_win32_wrapper_t *w = (gal_win32_wrapper_t *)calloc(1, sizeof(gal_win32_wrapper_t));
    if (!w) return GAL_ERR_NO_MEMORY;
    w->config = *config;
    w->rust_handle = gal_win32_rs_create(
        config->default_encoding,
        config->save_dir_path,
        config->font_dir_path,
        win32_log_trampoline,
        win32_text_trampoline,
        w
    );
    if (!w->rust_handle) {
        free(w);
        return GAL_ERR_NO_MEMORY;
    }
    gal_jit_probe_result_t probe;
    gal_jit_probe(&probe);
    bool effective_jit = config->jit_available && probe.jit_available_direct;
    gal_win32_rs_notify_jit(
        w->rust_handle,
        effective_jit,
        config->jit_enabled,
        config->jit_code_cache_limit_mb
    );
    *out_ctx = w;
    return GAL_OK;
}

static gal_result_t win32_load_game(void *ctx, const gal_game_launch_params_t *params) {
    if (!ctx || !params || !params->game_root_path) return GAL_ERR_INVALID_ARG;
    gal_win32_wrapper_t *w = (gal_win32_wrapper_t *)ctx;
    int rc = gal_win32_rs_load(
        w->rust_handle,
        params->game_root_path,
        params->entry_file_path,
        params->encoding_override,
        params->custom_font_path,
        params->viewport_width,
        params->viewport_height
    );
    return (gal_result_t)rc;
}

static gal_result_t win32_frame_step(void *ctx, double delta_seconds) {
    if (!ctx) return GAL_ERR_INVALID_ARG;
    gal_win32_wrapper_t *w = (gal_win32_wrapper_t *)ctx;
    uint64_t ms = (uint64_t)(delta_seconds * 1000.0);
    return (gal_result_t)gal_win32_rs_step(w->rust_handle, ms > 0 ? ms : 16);
}

static gal_result_t win32_send_input(void *ctx, const gal_input_event_t *event) {
    if (!ctx || !event) return GAL_ERR_INVALID_ARG;
    gal_win32_wrapper_t *w = (gal_win32_wrapper_t *)ctx;
    switch (event->type) {
    case GAL_INPUT_POINTER_DOWN:
    case GAL_INPUT_POINTER_MOVE:
    case GAL_INPUT_POINTER_UP:
        return (gal_result_t)gal_win32_rs_pointer(
            w->rust_handle,
            (int)event->type,
            event->x,
            event->y,
            event->pointer_id
        );
    case GAL_INPUT_ACTION:
        return (gal_result_t)gal_win32_rs_action(w->rust_handle, (int)event->action);
    case GAL_INPUT_KEY_DOWN:
        return (gal_result_t)gal_win32_rs_key(w->rust_handle, 1, event->key_code);
    case GAL_INPUT_KEY_UP:
        return (gal_result_t)gal_win32_rs_key(w->rust_handle, 0, event->key_code);
    default:
        return GAL_OK;
    }
}

static gal_result_t win32_get_video_surface(void *ctx, gal_video_surface_t *out_surface) {
    if (!ctx || !out_surface) return GAL_ERR_INVALID_ARG;
    gal_win32_wrapper_t *w = (gal_win32_wrapper_t *)ctx;
    const void *pixels = NULL;
    uint32_t width = 0, height = 0, stride = 0;
    bool dirty = false;
    gal_win32_rs_get_frame(w->rust_handle, &pixels, &width, &height, &stride, &dirty);
    out_surface->backend = GAL_SURFACE_BACKEND_SOFTWARE_BUFFER;
    out_surface->pixel_format = GAL_PIXEL_FORMAT_RGBA8888;
    out_surface->width = width;
    out_surface->height = height;
    out_surface->stride_bytes = stride;
    out_surface->pixel_buffer = pixels;
    out_surface->metal_texture_handle = NULL;
    out_surface->frame_dirty = dirty;
    return GAL_OK;
}

static uint32_t win32_audio_callback(
    void *ctx,
    float *out_pcm,
    uint32_t frame_count,
    uint32_t sample_rate,
    uint32_t channels
) {
    if (!ctx || !out_pcm || frame_count == 0) return 0;
    gal_win32_wrapper_t *w = (gal_win32_wrapper_t *)ctx;
    return gal_win32_rs_audio(w->rust_handle, out_pcm, frame_count, sample_rate, channels);
}

static void win32_notify_jit_changed(void *ctx, bool jit_available, bool jit_enabled, uint32_t cache_limit_mb) {
    if (!ctx) return;
    gal_win32_wrapper_t *w = (gal_win32_wrapper_t *)ctx;
    gal_jit_probe_result_t probe;
    gal_jit_probe(&probe);
    gal_win32_rs_notify_jit(w->rust_handle, jit_available && probe.jit_available_direct, jit_enabled, cache_limit_mb);
}

static bool win32_krkr_plugin_loader(
    const char *game_root_path,
    const char *dll_path,
    const char *plugin_name,
    gal_win32_krkr_plugin_result_t *out_result,
    void *userdata
) {
    (void)userdata;
    if (!out_result) return false;
    return gal_win32_rs_load_krkr_plugin(
        game_root_path,
        dll_path,
        plugin_name,
        &out_result->loaded,
        &out_result->v2link_succeeded,
        &out_result->v2link_hr,
        &out_result->export_count,
        &out_result->queries_handled,
        out_result->diagnostic,
        sizeof(out_result->diagnostic)
    );
}

static void win32_krkr_plugin_reset(void *userdata) {
    (void)userdata;
    gal_win32_rs_reset_krkr_plugins();
}

static void win32_set_text_hook(void *ctx, bool enabled) {
    if (!ctx) return;
    gal_win32_rs_set_text_hook(((gal_win32_wrapper_t *)ctx)->rust_handle, enabled);
}

static void win32_set_encoding(void *ctx, const char *encoding_name) {
    if (!ctx || !encoding_name) return;
    gal_win32_rs_set_encoding(((gal_win32_wrapper_t *)ctx)->rust_handle, encoding_name);
}

static const char *win32_last_error(void *ctx) {
    if (!ctx) return NULL;
    return gal_win32_rs_last_error(((gal_win32_wrapper_t *)ctx)->rust_handle);
}

static void win32_teardown(void *ctx) {
    if (!ctx) return;
    gal_win32_wrapper_t *w = (gal_win32_wrapper_t *)ctx;
    gal_win32_rs_destroy(w->rust_handle);
    free(w);
}

static const gal_core_vtable_t g_win32_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.win32",
        "GalWin32Core (Blink ARM64 JIT + retrowin32 HLE + ANGLE D3D)",
        "0.7.5-retrowin32-blink",
        "Apache-2.0",
        GAL_ENGINE_WINDOWS_PE,
        GAL_JIT_BACKEND_EXPERIMENTAL_X86,
        false,
        true
    },
    win32_init,
    win32_load_game,
    win32_frame_step,
    win32_send_input,
    win32_get_video_surface,
    win32_audio_callback,
    NULL,
    NULL,
    NULL,
    win32_notify_jit_changed,
    win32_set_text_hook,
    win32_set_encoding,
    win32_last_error,
    win32_teardown
};

GAL_API gal_result_t gal_core_win32_register(void) {
    gal_win32_register_krkr_plugin_bridge(
        win32_krkr_plugin_loader,
        win32_krkr_plugin_reset,
        NULL
    );
    return gal_core_register_vtable(&g_win32_vtable);
}
