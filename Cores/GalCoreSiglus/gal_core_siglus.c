#include "gal_core_abi.h"
#include "gal_native_cores.h"

#include <stdlib.h>

typedef struct GalSiglusHandle GalSiglusHandle;
typedef void (*gal_siglus_text_cb_t)(const char *speaker, const char *utf8_text, void *userdata);
typedef void (*gal_siglus_log_cb_t)(int level, const char *msg, void *userdata);

extern GalSiglusHandle *gal_siglus_rs_create(
    const char *default_encoding,
    gal_siglus_log_cb_t log_cb,
    gal_siglus_text_cb_t text_cb,
    void *userdata
);
extern int gal_siglus_rs_load(
    GalSiglusHandle *ptr,
    const char *game_root,
    const char *entry_file,
    const char *encoding_override,
    uint32_t viewport_width,
    uint32_t viewport_height
);
extern int gal_siglus_rs_step(GalSiglusHandle *ptr, uint64_t delta_ms);
extern int gal_siglus_rs_pointer(GalSiglusHandle *ptr, int ev_type, float nx, float ny, uint32_t button_id);
extern int gal_siglus_rs_action(GalSiglusHandle *ptr, int action);
extern int gal_siglus_rs_key(GalSiglusHandle *ptr, int is_down, uint32_t key_code);
extern int gal_siglus_rs_get_frame(
    GalSiglusHandle *ptr,
    const void **out_pixels,
    uint32_t *out_w,
    uint32_t *out_h,
    uint32_t *out_stride,
    bool *out_dirty
);
extern int gal_siglus_rs_save(GalSiglusHandle *ptr, uint32_t slot);
extern int gal_siglus_rs_load_slot(GalSiglusHandle *ptr, uint32_t slot);
extern void gal_siglus_rs_set_text_hook(GalSiglusHandle *ptr, bool enabled);
extern void gal_siglus_rs_set_encoding(GalSiglusHandle *ptr, const char *encoding);
extern const char *gal_siglus_rs_last_error(const GalSiglusHandle *ptr);
extern void gal_siglus_rs_destroy(GalSiglusHandle *ptr);

typedef struct gal_siglus_wrapper {
    gal_core_init_config_t config;
    GalSiglusHandle *rust_handle;
} gal_siglus_wrapper_t;

static void siglus_log_trampoline(int level, const char *msg, void *userdata) {
    gal_siglus_wrapper_t *w = (gal_siglus_wrapper_t *)userdata;
    if (!w || !w->config.log_cb || !msg) return;
    gal_log_level_t lvl = GAL_LOG_INFO;
    if (level <= 0) lvl = GAL_LOG_DEBUG;
    else if (level == 2) lvl = GAL_LOG_WARN;
    else if (level >= 3) lvl = GAL_LOG_ERROR;
    w->config.log_cb(lvl, "galnexus.siglus", msg, w->config.host_userdata);
}

static void siglus_text_trampoline(const char *speaker, const char *utf8_text, void *userdata) {
    gal_siglus_wrapper_t *w = (gal_siglus_wrapper_t *)userdata;
    if (!w || !w->config.text_hook_cb || !utf8_text || utf8_text[0] == '\0') return;
    w->config.text_hook_cb(speaker ? speaker : "", utf8_text, w->config.host_userdata);
}

static gal_result_t siglus_init(const gal_core_init_config_t *config, void **out_ctx) {
    if (!config || !out_ctx) return GAL_ERR_INVALID_ARG;
    if (config->abi_version != GAL_CORE_ABI_VERSION) return GAL_ERR_ABI_MISMATCH;
    gal_siglus_wrapper_t *w = (gal_siglus_wrapper_t *)calloc(1, sizeof(gal_siglus_wrapper_t));
    if (!w) return GAL_ERR_NO_MEMORY;
    w->config = *config;
    w->rust_handle = gal_siglus_rs_create(
        config->default_encoding,
        siglus_log_trampoline,
        siglus_text_trampoline,
        w
    );
    if (!w->rust_handle) {
        free(w);
        return GAL_ERR_NO_MEMORY;
    }
    *out_ctx = w;
    return GAL_OK;
}

static gal_result_t siglus_load_game(void *ctx, const gal_game_launch_params_t *params) {
    if (!ctx || !params || !params->game_root_path) return GAL_ERR_INVALID_ARG;
    gal_siglus_wrapper_t *w = (gal_siglus_wrapper_t *)ctx;
    int rc = gal_siglus_rs_load(
        w->rust_handle,
        params->game_root_path,
        params->entry_file_path,
        params->encoding_override,
        params->viewport_width,
        params->viewport_height
    );
    return (gal_result_t)rc;
}

static gal_result_t siglus_frame_step(void *ctx, double delta_seconds) {
    if (!ctx) return GAL_ERR_INVALID_ARG;
    gal_siglus_wrapper_t *w = (gal_siglus_wrapper_t *)ctx;
    uint64_t ms = (uint64_t)(delta_seconds * 1000.0);
    return (gal_result_t)gal_siglus_rs_step(w->rust_handle, ms > 0 ? ms : 16);
}

static gal_result_t siglus_send_input(void *ctx, const gal_input_event_t *event) {
    if (!ctx || !event) return GAL_ERR_INVALID_ARG;
    gal_siglus_wrapper_t *w = (gal_siglus_wrapper_t *)ctx;
    switch (event->type) {
    case GAL_INPUT_POINTER_DOWN:
    case GAL_INPUT_POINTER_MOVE:
    case GAL_INPUT_POINTER_UP:
        return (gal_result_t)gal_siglus_rs_pointer(
            w->rust_handle,
            (int)event->type,
            event->x,
            event->y,
            event->pointer_id
        );
    case GAL_INPUT_ACTION:
        return (gal_result_t)gal_siglus_rs_action(w->rust_handle, (int)event->action);
    case GAL_INPUT_KEY_DOWN:
        return (gal_result_t)gal_siglus_rs_key(w->rust_handle, 1, event->key_code);
    case GAL_INPUT_KEY_UP:
        return (gal_result_t)gal_siglus_rs_key(w->rust_handle, 0, event->key_code);
    default:
        return GAL_OK;
    }
}

static gal_result_t siglus_get_video_surface(void *ctx, gal_video_surface_t *out_surface) {
    if (!ctx || !out_surface) return GAL_ERR_INVALID_ARG;
    gal_siglus_wrapper_t *w = (gal_siglus_wrapper_t *)ctx;
    const void *pixels = NULL;
    uint32_t width = 0, height = 0, stride = 0;
    bool dirty = false;
    gal_siglus_rs_get_frame(w->rust_handle, &pixels, &width, &height, &stride, &dirty);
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

static uint32_t siglus_audio_callback(void *ctx, float *out_pcm, uint32_t frame_count, uint32_t sample_rate, uint32_t channels) {
    (void)ctx; (void)out_pcm; (void)frame_count; (void)sample_rate; (void)channels;
    return 0;
}

static gal_result_t siglus_save_state(void *ctx, uint32_t slot, const char *save_path) {
    if (!ctx) return GAL_ERR_INVALID_ARG;
    gal_siglus_wrapper_t *w = (gal_siglus_wrapper_t *)ctx;
    int rc = gal_siglus_rs_save(w->rust_handle, slot);
    if (rc == 0 && w->config.save_notify_cb) {
        w->config.save_notify_cb(slot, save_path ? save_path : w->config.save_dir_path, w->config.host_userdata);
    }
    return (gal_result_t)rc;
}

static gal_result_t siglus_load_state(void *ctx, uint32_t slot, const char *save_path) {
    (void)save_path;
    if (!ctx) return GAL_ERR_INVALID_ARG;
    gal_siglus_wrapper_t *w = (gal_siglus_wrapper_t *)ctx;
    return (gal_result_t)gal_siglus_rs_load_slot(w->rust_handle, slot);
}

static void siglus_set_text_hook(void *ctx, bool enabled) {
    if (!ctx) return;
    gal_siglus_rs_set_text_hook(((gal_siglus_wrapper_t *)ctx)->rust_handle, enabled);
}

static void siglus_set_encoding(void *ctx, const char *encoding_name) {
    if (!ctx || !encoding_name) return;
    gal_siglus_rs_set_encoding(((gal_siglus_wrapper_t *)ctx)->rust_handle, encoding_name);
}

static const char *siglus_last_error(void *ctx) {
    if (!ctx) return NULL;
    return gal_siglus_rs_last_error(((gal_siglus_wrapper_t *)ctx)->rust_handle);
}

static void siglus_teardown(void *ctx) {
    if (!ctx) return;
    gal_siglus_wrapper_t *w = (gal_siglus_wrapper_t *)ctx;
    gal_siglus_rs_destroy(w->rust_handle);
    free(w);
}

static const gal_core_vtable_t g_siglus_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.siglus",
        "SiglusEngine (siglus_rs wgpu Metal)",
        "1.0.0-siglus_rs",
        "MPL-2.0",
        GAL_ENGINE_SIGLUS,
        GAL_JIT_BACKEND_NONE,
        true,
        true
    },
    siglus_init,
    siglus_load_game,
    siglus_frame_step,
    siglus_send_input,
    siglus_get_video_surface,
    siglus_audio_callback,
    siglus_save_state,
    siglus_load_state,
    NULL,
    NULL,
    siglus_set_text_hook,
    siglus_set_encoding,
    siglus_last_error,
    siglus_teardown
};

GAL_API gal_result_t gal_core_siglus_register(void) {
    return gal_core_register_vtable(&g_siglus_vtable);
}
