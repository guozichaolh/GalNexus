#include "gal_core_abi.h"
#include "gal_native_cores.h"

#include <stdlib.h>

typedef struct GalRealLiveHandle GalRealLiveHandle;
typedef void (*gal_reallive_text_cb_t)(const char *speaker, const char *utf8_text, void *userdata);
typedef void (*gal_reallive_log_cb_t)(int level, const char *msg, void *userdata);

extern GalRealLiveHandle *gal_reallive_rs_create(
    const char *save_dir,
    const char *cache_dir,
    const char *default_encoding,
    gal_reallive_log_cb_t log_cb,
    gal_reallive_text_cb_t text_cb,
    void *userdata
);
extern int gal_reallive_rs_load(GalRealLiveHandle *ptr, const char *game_root, const char *entry_file, const char *encoding_override);
extern int gal_reallive_rs_step(GalRealLiveHandle *ptr, uint64_t delta_ms);
extern int gal_reallive_rs_pointer(GalRealLiveHandle *ptr, int ev_type, float nx, float ny, uint32_t button_id);
extern int gal_reallive_rs_action(GalRealLiveHandle *ptr, int action);
extern int gal_reallive_rs_get_frame(
    GalRealLiveHandle *ptr,
    const void **out_pixels,
    uint32_t *out_w,
    uint32_t *out_h,
    uint32_t *out_stride,
    bool *out_dirty
);
extern int gal_reallive_rs_save(GalRealLiveHandle *ptr, uint32_t slot);
extern int gal_reallive_rs_load_slot(GalRealLiveHandle *ptr, uint32_t slot);
extern void gal_reallive_rs_set_text_hook(GalRealLiveHandle *ptr, bool enabled);
extern void gal_reallive_rs_set_encoding(GalRealLiveHandle *ptr, const char *encoding);
extern const char *gal_reallive_rs_last_error(const GalRealLiveHandle *ptr);
extern void gal_reallive_rs_destroy(GalRealLiveHandle *ptr);

typedef struct gal_reallive_wrapper {
    gal_core_init_config_t config;
    GalRealLiveHandle *rust_handle;
} gal_reallive_wrapper_t;

static void reallive_log_trampoline(int level, const char *msg, void *userdata) {
    gal_reallive_wrapper_t *w = (gal_reallive_wrapper_t *)userdata;
    if (!w || !w->config.log_cb || !msg) return;
    gal_log_level_t lvl = GAL_LOG_INFO;
    if (level <= 0) lvl = GAL_LOG_DEBUG;
    else if (level == 2) lvl = GAL_LOG_WARN;
    else if (level >= 3) lvl = GAL_LOG_ERROR;
    w->config.log_cb(lvl, "galnexus.rlvm", msg, w->config.host_userdata);
}

static void reallive_text_trampoline(const char *speaker, const char *utf8_text, void *userdata) {
    gal_reallive_wrapper_t *w = (gal_reallive_wrapper_t *)userdata;
    if (!w || !w->config.text_hook_cb || !utf8_text || utf8_text[0] == '\0') return;
    w->config.text_hook_cb(speaker ? speaker : "", utf8_text, w->config.host_userdata);
}

static gal_result_t reallive_init(const gal_core_init_config_t *config, void **out_ctx) {
    if (!config || !out_ctx) return GAL_ERR_INVALID_ARG;
    if (config->abi_version != GAL_CORE_ABI_VERSION) return GAL_ERR_ABI_MISMATCH;
    gal_reallive_wrapper_t *w = (gal_reallive_wrapper_t *)calloc(1, sizeof(gal_reallive_wrapper_t));
    if (!w) return GAL_ERR_NO_MEMORY;
    w->config = *config;
    w->rust_handle = gal_reallive_rs_create(
        config->save_dir_path,
        config->cache_dir_path,
        config->default_encoding,
        reallive_log_trampoline,
        reallive_text_trampoline,
        w
    );
    if (!w->rust_handle) {
        free(w);
        return GAL_ERR_NO_MEMORY;
    }
    *out_ctx = w;
    return GAL_OK;
}

static gal_result_t reallive_load_game(void *ctx, const gal_game_launch_params_t *params) {
    if (!ctx || !params || !params->game_root_path) return GAL_ERR_INVALID_ARG;
    gal_reallive_wrapper_t *w = (gal_reallive_wrapper_t *)ctx;
    int rc = gal_reallive_rs_load(w->rust_handle, params->game_root_path, params->entry_file_path, params->encoding_override);
    return (gal_result_t)rc;
}

static gal_result_t reallive_frame_step(void *ctx, double delta_seconds) {
    if (!ctx) return GAL_ERR_INVALID_ARG;
    gal_reallive_wrapper_t *w = (gal_reallive_wrapper_t *)ctx;
    uint64_t ms = (uint64_t)(delta_seconds * 1000.0);
    return (gal_result_t)gal_reallive_rs_step(w->rust_handle, ms > 0 ? ms : 16);
}

static gal_result_t reallive_send_input(void *ctx, const gal_input_event_t *event) {
    if (!ctx || !event) return GAL_ERR_INVALID_ARG;
    gal_reallive_wrapper_t *w = (gal_reallive_wrapper_t *)ctx;
    switch (event->type) {
    case GAL_INPUT_POINTER_DOWN:
    case GAL_INPUT_POINTER_MOVE:
    case GAL_INPUT_POINTER_UP:
        return (gal_result_t)gal_reallive_rs_pointer(w->rust_handle, (int)event->type, event->x, event->y, event->pointer_id);
    case GAL_INPUT_ACTION:
        return (gal_result_t)gal_reallive_rs_action(w->rust_handle, (int)event->action);
    case GAL_INPUT_KEY_DOWN:
        if (event->key_code == 13) return (gal_result_t)gal_reallive_rs_action(w->rust_handle, GAL_ACTION_CONFIRM);
        if (event->key_code == 27) return (gal_result_t)gal_reallive_rs_action(w->rust_handle, GAL_ACTION_CANCEL_MENU);
        return GAL_OK;
    default:
        return GAL_OK;
    }
}

static gal_result_t reallive_get_video_surface(void *ctx, gal_video_surface_t *out_surface) {
    if (!ctx || !out_surface) return GAL_ERR_INVALID_ARG;
    gal_reallive_wrapper_t *w = (gal_reallive_wrapper_t *)ctx;
    const void *pixels = NULL;
    uint32_t width = 0, height = 0, stride = 0;
    bool dirty = false;
    gal_reallive_rs_get_frame(w->rust_handle, &pixels, &width, &height, &stride, &dirty);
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

static uint32_t reallive_audio_callback(void *ctx, float *out_pcm, uint32_t frame_count, uint32_t sample_rate, uint32_t channels) {
    (void)ctx; (void)out_pcm; (void)frame_count; (void)sample_rate; (void)channels;
    return 0;
}

static gal_result_t reallive_save_state(void *ctx, uint32_t slot, const char *save_path) {
    if (!ctx) return GAL_ERR_INVALID_ARG;
    gal_reallive_wrapper_t *w = (gal_reallive_wrapper_t *)ctx;
    int rc = gal_reallive_rs_save(w->rust_handle, slot);
    if (rc == 0 && w->config.save_notify_cb) {
        w->config.save_notify_cb(slot, save_path ? save_path : w->config.save_dir_path, w->config.host_userdata);
    }
    return (gal_result_t)rc;
}

static gal_result_t reallive_load_state(void *ctx, uint32_t slot, const char *save_path) {
    (void)save_path;
    if (!ctx) return GAL_ERR_INVALID_ARG;
    gal_reallive_wrapper_t *w = (gal_reallive_wrapper_t *)ctx;
    return (gal_result_t)gal_reallive_rs_load_slot(w->rust_handle, slot);
}

static void reallive_set_text_hook(void *ctx, bool enabled) {
    if (!ctx) return;
    gal_reallive_rs_set_text_hook(((gal_reallive_wrapper_t *)ctx)->rust_handle, enabled);
}

static void reallive_set_encoding(void *ctx, const char *encoding_name) {
    if (!ctx || !encoding_name) return;
    gal_reallive_rs_set_encoding(((gal_reallive_wrapper_t *)ctx)->rust_handle, encoding_name);
}

static const char *reallive_last_error(void *ctx) {
    if (!ctx) return NULL;
    return gal_reallive_rs_last_error(((gal_reallive_wrapper_t *)ctx)->rust_handle);
}

static void reallive_teardown(void *ctx) {
    if (!ctx) return;
    gal_reallive_wrapper_t *w = (gal_reallive_wrapper_t *)ctx;
    gal_reallive_rs_destroy(w->rust_handle);
    free(w);
}

static const gal_core_vtable_t g_reallive_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.rlvm",
        "RealLive (siglus_rs crates/reallive)",
        "0.1.0-siglus_rs",
        "MPL-2.0",
        GAL_ENGINE_REALLIVE,
        GAL_JIT_BACKEND_NONE,
        true,
        true
    },
    reallive_init,
    reallive_load_game,
    reallive_frame_step,
    reallive_send_input,
    reallive_get_video_surface,
    reallive_audio_callback,
    reallive_save_state,
    reallive_load_state,
    NULL,
    NULL,
    reallive_set_text_hook,
    reallive_set_encoding,
    reallive_last_error,
    reallive_teardown
};

GAL_API gal_result_t gal_core_reallive_register(void) {
    return gal_core_register_vtable(&g_reallive_vtable);
}
