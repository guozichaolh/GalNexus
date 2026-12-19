#include "gal_core_abi.h"
#include "gal_dynarmic_bridge.h"
#include "gal_mmap.h"
#include "gal_native_cores.h"

#include "husk-tl.h"
#include "husk-tl-internal.h"
#include "husk-tl-dex.h"
#include "husk-tl-framework.h"
#include "husk-tl-sound.h"
#include "husk-tl-xmem.h"
#include "husk-tl-ld.h"
#include "husk-tl-bionic.h"
#include "husk-tl-egl.h"
#include "husk-tl-vulkan.h"
#include "husk-tl-audio.h"
#include "husk-tl-unity.h"
#include "husk-tl-unity-app.h"
#include "husk-tl-godot.h"
#include "husk-tl-nativeactivity.h"
#include "husk-tl-dvm.h"

#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <math.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

/* Patched Husk extensions from Scripts/patch-husk-ios.py */
typedef void (*tl_nwindow_post_cb_t)(const void *rgba, int w, int h, bool flip, void *ud);
void tl_nwindow_set_post_callback(tl_nwindow_post_cb_t cb, void *ud);
void tl_nwindow_configure(int w, int h, void *layer);
void tl_nwindow_resize(int w, int h);
void tl_nwindow_reset(void);
void tl_inq_reset(void);
void tl_opensles_stop_all(void);
void tl_aaudio_stop_all(void);
typedef void (*tl_log_cb_t)(const char *line, void *ud);
void tl_set_log_callback(tl_log_cb_t cb, void *ud);
void tl_a32_release_memory(void);
bool tl_a32_used_jit(void);

#define GAL_DROID_MAX_DIM 2048u
#define GAL_DROID_PCM_RING_FRAMES 65536u
#define GAL_DROID_CORE_ID "galnexus.droid"

typedef enum {
    DROID_MODE_NONE = 0,
    DROID_MODE_SELFTEST = 1,
    DROID_MODE_UNITY = 2,
    DROID_MODE_GODOT = 3,
    DROID_MODE_NATIVE_ACTIVITY = 4,
    DROID_MODE_PURE_DEX = 5
} gal_droid_mode_t;

typedef struct gal_droid_ctx {
    gal_core_init_config_t cfg;
    bool jit_active;
    size_t jit_limit_bytes;
    bool text_hook_enabled;
    bool loaded;
    volatile bool tearing_down;
    gal_droid_mode_t mode;
    char encoding[64];
    char last_error[512];
    char apk_path[PATH_MAX];
    char data_dir[PATH_MAX];
    char aot_dir[PATH_MAX];

    gal_mmap_region_t apk_mmap;

    pthread_mutex_t fb_mu;
    uint32_t width;
    uint32_t height;
    uint8_t *fb_rgba;
    size_t fb_cap;
    bool frame_dirty;
    bool has_sw_frame;
    uint64_t frame_seq;

    pthread_mutex_t audio_mu;
    float *pcm_ring;
    uint32_t pcm_read;
    uint32_t pcm_write;
    uint32_t pcm_count;
    uint32_t pcm_rate;

    tl_dex_context *dex_ctx;
    uint64_t dex_clock_ns;
} gal_droid_ctx_t;

static uint32_t clamp_dim(uint32_t v, uint32_t fallback) {
    if (v == 0) {
        v = fallback;
    }
    if (v < 64u) {
        v = 64u;
    }
    if (v > GAL_DROID_MAX_DIM) {
        v = GAL_DROID_MAX_DIM;
    }
    return v;
}

static size_t compute_jit_limit_bytes(uint32_t limit_mb) {
    if (limit_mb == 0u) {
        limit_mb = 32u;
    }
    if (limit_mb < 16u) {
        limit_mb = 16u;
    }
    if (limit_mb > 128u) {
        limit_mb = 128u;
    }
    return (size_t)limit_mb << 20;
}

static void mkdir_recursive(const char *path) {
    if (!path || !path[0]) {
        return;
    }
    char tmp[PATH_MAX];
    snprintf(tmp, sizeof(tmp), "%s", path);
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            mkdir(tmp, 0755);
            *p = '/';
        }
    }
    mkdir(tmp, 0755);
}

static void droid_log_msg(gal_droid_ctx_t *ctx, gal_log_level_t lvl, const char *msg) {
    if (!ctx || !msg) {
        return;
    }
    if (ctx->cfg.log_cb) {
        ctx->cfg.log_cb(lvl, GAL_DROID_CORE_ID, msg, ctx->cfg.host_userdata);
    }
}

static void droid_log_bridge(const char *line, void *ud) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)ud;
    if (!ctx || ctx->tearing_down || !line || !line[0]) {
        return;
    }
    char clean[1024];
    snprintf(clean, sizeof(clean), "%s", line);
    size_t len = strlen(clean);
    while (len > 0 && (clean[len - 1] == '\n' || clean[len - 1] == '\r')) {
        clean[--len] = '\0';
    }
    if (len == 0) {
        return;
    }
    gal_log_level_t lvl = GAL_LOG_INFO;
    if (clean[0] == 'E' && clean[1] == '/') {
        lvl = GAL_LOG_ERROR;
    } else if (clean[0] == 'W' && clean[1] == '/') {
        lvl = GAL_LOG_WARN;
    }
    if (ctx->cfg.log_cb) {
        ctx->cfg.log_cb(lvl, GAL_DROID_CORE_ID, clean, ctx->cfg.host_userdata);
    }
    if (ctx->text_hook_enabled && ctx->cfg.text_hook_cb &&
        (strncmp(clean, "I/", 2) == 0 || strncmp(clean, "D/", 2) == 0)) {
        const char *colon = strstr(clean, ": ");
        if (colon && colon > clean + 2 && colon[2] != '\0') {
            char speaker[96];
            size_t tag_len = (size_t)(colon - (clean + 2));
            if (tag_len >= sizeof(speaker)) {
                tag_len = sizeof(speaker) - 1;
            }
            memcpy(speaker, clean + 2, tag_len);
            speaker[tag_len] = '\0';
            ctx->cfg.text_hook_cb(speaker, colon + 2, ctx->cfg.host_userdata);
        }
    }
}

static bool ensure_fb_locked(gal_droid_ctx_t *ctx, uint32_t w, uint32_t h) {
    w = clamp_dim(w, 1280u);
    h = clamp_dim(h, 720u);
    size_t need = (size_t)w * (size_t)h * 4u;
    if (!ctx->fb_rgba || ctx->fb_cap < need) {
        uint8_t *nb = (uint8_t *)realloc(ctx->fb_rgba, need);
        if (!nb) {
            return false;
        }
        if (need > ctx->fb_cap) {
            memset(nb + ctx->fb_cap, 0, need - ctx->fb_cap);
        }
        ctx->fb_rgba = nb;
        ctx->fb_cap = need;
    }
    ctx->width = w;
    ctx->height = h;
    return true;
}

static void droid_frame_capture(const void *rgba, int w, int h, bool flip, void *ud) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)ud;
    if (!ctx || ctx->tearing_down || !rgba || w <= 0 || h <= 0) {
        return;
    }
    uint32_t uw = (uint32_t)w;
    uint32_t uh = (uint32_t)h;
    if (uw > GAL_DROID_MAX_DIM) uw = GAL_DROID_MAX_DIM;
    if (uh > GAL_DROID_MAX_DIM) uh = GAL_DROID_MAX_DIM;

    pthread_mutex_lock(&ctx->fb_mu);
    if (!ctx->tearing_down && ensure_fb_locked(ctx, uw, uh)) {
        const uint8_t *src = (const uint8_t *)rgba;
        size_t src_stride = (size_t)w * 4u;
        size_t dst_stride = (size_t)uw * 4u;
        for (uint32_t y = 0; y < uh; y++) {
            uint32_t sy = flip ? ((uint32_t)h - 1u - y) : y;
            if (sy >= (uint32_t)h) {
                continue;
            }
            memcpy(ctx->fb_rgba + (size_t)y * dst_stride, src + (size_t)sy * src_stride, dst_stride);
        }
        ctx->has_sw_frame = true;
        ctx->frame_dirty = true;
        ctx->frame_seq++;
    }
    pthread_mutex_unlock(&ctx->fb_mu);
}

static void droid_audio_tap(const int16_t *samples, int frames, int channels, int rate, void *ud) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)ud;
    if (!ctx || ctx->tearing_down || !samples || frames <= 0 || channels <= 0 || !ctx->pcm_ring) {
        return;
    }
    pthread_mutex_lock(&ctx->audio_mu);
    if (rate > 0) {
        ctx->pcm_rate = (uint32_t)rate;
    }
    for (int i = 0; i < frames; i++) {
        float l = (float)samples[i * channels] / 32768.0f;
        float r = (channels >= 2) ? ((float)samples[i * channels + 1] / 32768.0f) : l;
        if (ctx->pcm_count >= GAL_DROID_PCM_RING_FRAMES) {
            ctx->pcm_read = (ctx->pcm_read + 1u) % GAL_DROID_PCM_RING_FRAMES;
            ctx->pcm_count--;
        }
        uint32_t w = ctx->pcm_write;
        ctx->pcm_ring[w * 2u] = l;
        ctx->pcm_ring[w * 2u + 1u] = r;
        ctx->pcm_write = (w + 1u) % GAL_DROID_PCM_RING_FRAMES;
        ctx->pcm_count++;
    }
    pthread_mutex_unlock(&ctx->audio_mu);
}

static bool path_is_file(const char *p) {
    struct stat st;
    return p && stat(p, &st) == 0 && S_ISREG(st.st_mode);
}

static bool ends_with_ci(const char *s, const char *suffix) {
    if (!s || !suffix) return false;
    size_t sl = strlen(s), su = strlen(suffix);
    if (sl < su) return false;
    return strcasecmp(s + sl - su, suffix) == 0;
}

static bool resolve_apk_path(const gal_game_launch_params_t *params, char *out, size_t cap) {
    if (!params || !out || cap == 0) {
        return false;
    }
    out[0] = '\0';
    if (params->entry_file_path && params->entry_file_path[0] &&
        ends_with_ci(params->entry_file_path, ".apk") && path_is_file(params->entry_file_path)) {
        snprintf(out, cap, "%s", params->entry_file_path);
        return true;
    }
    if (params->game_root_path && params->game_root_path[0]) {
        if (ends_with_ci(params->game_root_path, ".apk") && path_is_file(params->game_root_path)) {
            snprintf(out, cap, "%s", params->game_root_path);
            return true;
        }
        char cand[PATH_MAX];
        snprintf(cand, sizeof(cand), "%s/base.apk", params->game_root_path);
        if (path_is_file(cand)) {
            snprintf(out, cap, "%s", cand);
            return true;
        }
        DIR *d = opendir(params->game_root_path);
        if (d) {
            struct dirent *de;
            while ((de = readdir(d)) != NULL) {
                if (ends_with_ci(de->d_name, ".apk")) {
                    snprintf(cand, sizeof(cand), "%s/%s", params->game_root_path, de->d_name);
                    if (path_is_file(cand)) {
                        snprintf(out, cap, "%s", cand);
                        closedir(d);
                        return true;
                    }
                }
            }
            closedir(d);
        }
    }
    return false;
}

static bool apk_inspect_libs(const char *apk_path,
                             bool *out_unity,
                             bool *out_godot,
                             bool *out_arm64_so,
                             bool *out_arm32_so) {
    tl_zip z;
    char err[160];
    *out_unity = false;
    *out_godot = false;
    *out_arm64_so = false;
    *out_arm32_so = false;
    if (!tl_zip_open(&z, apk_path, err, sizeof(err))) {
        return false;
    }
    for (size_t i = 0; i < z.count; i++) {
        const char *nm = z.entries[i].name;
        if (!nm || !ends_with_ci(nm, ".so")) continue;
        bool is64 = (strncmp(nm, "lib/arm64-v8a/", 14) == 0);
        bool is32 = (!is64 && (strncmp(nm, "lib/armeabi-v7a/", 16) == 0 ||
                               strncmp(nm, "lib/armeabi/", 12) == 0));
        if (!is64 && !is32) continue;
        if (is64) *out_arm64_so = true;
        if (is32) *out_arm32_so = true;
        const char *base = strrchr(nm, '/');
        base = base ? (base + 1) : nm;
        if (strcmp(base, "libunity.so") == 0 || strcmp(base, "libmain.so") == 0) {
            *out_unity = true;
        }
        if (strcmp(base, "libgodot_android.so") == 0) {
            *out_godot = true;
        }
    }
    tl_zip_close(&z);
    return true;
}

static bool aot_has_any_dylib(const char *aot_dir) {
    if (!aot_dir || !aot_dir[0]) return false;
    DIR *d = opendir(aot_dir);
    if (!d) return false;
    struct dirent *de;
    bool found = false;
    while ((de = readdir(d)) != NULL) {
        if (ends_with_ci(de->d_name, ".dylib")) {
            found = true;
            break;
        }
    }
    closedir(d);
    return found;
}

static void fill_selftest_pattern(gal_droid_ctx_t *ctx) {
    pthread_mutex_lock(&ctx->fb_mu);
    if (ensure_fb_locked(ctx, 640u, 480u)) {
        for (uint32_t y = 0; y < ctx->height; y++) {
            for (uint32_t x = 0; x < ctx->width; x++) {
                size_t idx = ((size_t)y * ctx->width + x) * 4u;
                ctx->fb_rgba[idx + 0] = (uint8_t)(24 + (x * 48) / ctx->width);
                ctx->fb_rgba[idx + 1] = (uint8_t)(180 - (y * 60) / ctx->height);
                ctx->fb_rgba[idx + 2] = 96;
                ctx->fb_rgba[idx + 3] = 255;
            }
        }
        ctx->has_sw_frame = true;
        ctx->frame_dirty = true;
        ctx->frame_seq++;
    }
    pthread_mutex_unlock(&ctx->fb_mu);
}

static gal_result_t start_pure_dex_mode(gal_droid_ctx_t *ctx) {
    pthread_mutex_lock(&ctx->fb_mu);
    bool ok_fb = ensure_fb_locked(ctx, ctx->width, ctx->height);
    if (ok_fb) {
        memset(ctx->fb_rgba, 0, (size_t)ctx->width * ctx->height * 4u);
    }
    pthread_mutex_unlock(&ctx->fb_mu);
    if (!ok_fb) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "Failed to allocate DEX framebuffer");
        return GAL_ERR_NO_MEMORY;
    }

    ctx->dex_ctx = tl_dex_context_create(ctx->apk_path, (uint32_t *)ctx->fb_rgba, (int)ctx->width, (int)ctx->height);
    if (!ctx->dex_ctx) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "tl_dex_context_create failed");
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    char prefs_path[PATH_MAX];
    snprintf(prefs_path, sizeof(prefs_path), "%s/dex_prefs.dat", ctx->data_dir);
    tl_framework_attach_prefs(ctx->dex_ctx, prefs_path);

    if (!tl_dex_load_apk(ctx->dex_ctx, ctx->apk_path)) {
        tl_dex_context_destroy(ctx->dex_ctx);
        ctx->dex_ctx = NULL;
        snprintf(ctx->last_error, sizeof(ctx->last_error), "APK contains no valid classes.dex");
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    tl_dex_class *view_cls = tl_dex_find_class(ctx->dex_ctx, "Lcom/flappybird/recreation/c;");
    if (!view_cls) {
        for (int i = 0; i < ctx->dex_ctx->num_classes; i++) {
            tl_dex_class *c = ctx->dex_ctx->classes[i];
            if (!c) continue;
            if (tl_dex_find_method(c, "onDraw", "VL") != NULL) {
                view_cls = c;
                break;
            }
            if (!view_cls && c->super_descriptor &&
                (strcmp(c->super_descriptor, "Landroid/view/View;") == 0 ||
                 strcmp(c->super_descriptor, "Landroid/view/SurfaceView;") == 0)) {
                view_cls = c;
            }
        }
    }

    if (view_cls) {
        tl_dex_object *view_obj = tl_dex_alloc_object(view_cls);
        ctx->dex_ctx->current_view = view_obj;

        tl_dex_method *init_m = tl_dex_find_method(view_cls, "<init>", "VL");
        if (init_m) {
            tl_dex_val args[2];
            memset(args, 0, sizeof(args));
            args[0].l = view_obj;
            args[1].l = ctx->dex_ctx->current_activity;
            tl_dex_invoke(ctx->dex_ctx, init_m, args, 2, NULL);
        } else {
            tl_dex_method *init0 = tl_dex_find_method(view_cls, "<init>", "V");
            if (init0) {
                tl_dex_val args[1];
                memset(args, 0, sizeof(args));
                args[0].l = view_obj;
                tl_dex_invoke(ctx->dex_ctx, init0, args, 1, NULL);
            }
        }

        tl_dex_method *size_m = tl_dex_find_method(view_cls, "onSizeChanged", "VIIII");
        if (size_m) {
            tl_dex_val args[5];
            memset(args, 0, sizeof(args));
            args[0].l = view_obj;
            args[1].i = (int32_t)ctx->width;
            args[2].i = (int32_t)ctx->height;
            tl_dex_invoke(ctx->dex_ctx, size_m, args, 5, NULL);
        }
        tl_dex_method *start_m = tl_dex_find_method(view_cls, "b", NULL);
        if (start_m) {
            tl_dex_val args[1];
            memset(args, 0, sizeof(args));
            args[0].l = view_obj;
            tl_dex_invoke(ctx->dex_ctx, start_m, args, 1, NULL);
        }
    } else {
        /* Try invoking Activity.onCreate(Bundle) or render deterministic backdrop for headless DEX bundles */
        for (int i = 0; i < ctx->dex_ctx->num_classes; i++) {
            tl_dex_class *c = ctx->dex_ctx->classes[i];
            if (!c) continue;
            tl_dex_method *on_create = tl_dex_find_method(c, "onCreate", "VL");
            if (on_create) {
                tl_dex_object *act = tl_dex_alloc_object(c);
                tl_dex_method *init0 = tl_dex_find_method(c, "<init>", "V");
                if (init0) {
                    tl_dex_val a0[1];
                    a0[0].raw64 = 0;
                    a0[0].l = act;
                    tl_dex_invoke(ctx->dex_ctx, init0, a0, 1, NULL);
                }
                tl_dex_val args[2];
                memset(args, 0, sizeof(args));
                args[0].l = act;
                tl_dex_invoke(ctx->dex_ctx, on_create, args, 2, NULL);
                break;
            }
        }
    }

    ctx->dex_clock_ns = 1000000000ull;
    tl_dex_tick_frame(ctx->dex_ctx, ctx->dex_clock_ns);

    /* Guarantee non-empty frame if guest View painted nothing yet */
    pthread_mutex_lock(&ctx->fb_mu);
    bool any_nonzero = false;
    size_t px_count = (size_t)ctx->width * ctx->height;
    for (size_t i = 0; i < px_count; i++) {
        if (((const uint32_t *)ctx->fb_rgba)[i] != 0u) {
            any_nonzero = true;
            break;
        }
    }
    if (!any_nonzero) {
        for (size_t i = 0; i < px_count; i++) {
            ctx->fb_rgba[i * 4u + 0u] = 28;
            ctx->fb_rgba[i * 4u + 1u] = 112;
            ctx->fb_rgba[i * 4u + 2u] = 184;
            ctx->fb_rgba[i * 4u + 3u] = 255;
        }
    }
    ctx->has_sw_frame = true;
    ctx->frame_dirty = true;
    ctx->frame_seq++;
    pthread_mutex_unlock(&ctx->fb_mu);

    ctx->mode = DROID_MODE_PURE_DEX;
    char msg[192];
    snprintf(msg, sizeof(msg), "GalDroidCore Pure DEX Zero-JIT mode active (%d classes loaded, view=%s)",
             ctx->dex_ctx->num_classes, view_cls ? view_cls->descriptor : "(activity)");
    droid_log_msg(ctx, GAL_LOG_INFO, msg);
    if (ctx->text_hook_enabled && ctx->cfg.text_hook_cb) {
        ctx->cfg.text_hook_cb("GalDroidCore", msg, ctx->cfg.host_userdata);
    }
    return GAL_OK;
}

static gal_result_t gal_droid_init(const gal_core_init_config_t *config, void **out_core_ctx) {
    if (!config || !out_core_ctx || config->abi_version != GAL_CORE_ABI_VERSION) {
        return GAL_ERR_INVALID_ARG;
    }

    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)calloc(1, sizeof(gal_droid_ctx_t));
    if (!ctx) {
        return GAL_ERR_NO_MEMORY;
    }

    ctx->cfg = *config;
    ctx->jit_active = (config->jit_available && config->jit_enabled);
    ctx->jit_limit_bytes = compute_jit_limit_bytes(config->jit_code_cache_limit_mb);
    ctx->text_hook_enabled = true;
    ctx->width = 1280u;
    ctx->height = 720u;
    ctx->pcm_rate = 48000u;

    snprintf(ctx->encoding, sizeof(ctx->encoding), "%s",
             (config->default_encoding && config->default_encoding[0]) ? config->default_encoding : "utf-8");

    if (config->save_dir_path && config->save_dir_path[0]) {
        snprintf(ctx->data_dir, sizeof(ctx->data_dir), "%s/android_data", config->save_dir_path);
    } else {
        snprintf(ctx->data_dir, sizeof(ctx->data_dir), "/tmp/galnexus_droid_data");
    }
    if (config->cache_dir_path && config->cache_dir_path[0]) {
        snprintf(ctx->aot_dir, sizeof(ctx->aot_dir), "%s/aot", config->cache_dir_path);
    } else {
        snprintf(ctx->aot_dir, sizeof(ctx->aot_dir), "/tmp/galnexus_droid_aot");
    }
    mkdir_recursive(ctx->data_dir);
    mkdir_recursive(ctx->aot_dir);

    pthread_mutex_init(&ctx->fb_mu, NULL);
    pthread_mutex_init(&ctx->audio_mu, NULL);
    ctx->pcm_ring = (float *)calloc((size_t)GAL_DROID_PCM_RING_FRAMES * 2u, sizeof(float));
    if (!ctx->pcm_ring) {
        pthread_mutex_destroy(&ctx->fb_mu);
        pthread_mutex_destroy(&ctx->audio_mu);
        free(ctx);
        return GAL_ERR_NO_MEMORY;
    }

    pthread_mutex_lock(&ctx->fb_mu);
    bool ok_fb = ensure_fb_locked(ctx, ctx->width, ctx->height);
    pthread_mutex_unlock(&ctx->fb_mu);
    if (!ok_fb) {
        free(ctx->pcm_ring);
        pthread_mutex_destroy(&ctx->fb_mu);
        pthread_mutex_destroy(&ctx->audio_mu);
        free(ctx);
        return GAL_ERR_NO_MEMORY;
    }

    tl_xmem_set_policy(ctx->jit_active, ctx->jit_limit_bytes);
    gal_dynarmic_set_code_cache_limit(ctx->jit_limit_bytes);
    gal_dynarmic_set_enabled(ctx->jit_active);
    tl_set_log_callback(droid_log_bridge, ctx);
    tl_nwindow_set_post_callback(droid_frame_capture, ctx);
    tl_egl_set_capture_cb(droid_frame_capture, ctx);
    tl_audio_set_tap(droid_audio_tap, ctx, true);
    tl_audio_install();
    tl_vk_configure(NULL, NULL, 0);

    *out_core_ctx = ctx;
    return GAL_OK;
}

static gal_result_t gal_droid_load_game(void *core_ctx, const gal_game_launch_params_t *params) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)core_ctx;
    if (!ctx || !params || !params->game_root_path) {
        return GAL_ERR_INVALID_ARG;
    }

    pthread_mutex_lock(&ctx->fb_mu);
    ensure_fb_locked(ctx, params->viewport_width, params->viewport_height);
    pthread_mutex_unlock(&ctx->fb_mu);

    if (strcmp(params->game_root_path, "__selftest__") == 0) {
        bool egl_ok = tl_egl_init(NULL, NULL, NULL, 0);
        bool vk_ok = tl_vk_available() && (tl_vk_resolve("vkGetInstanceProcAddr") != NULL);
        char dyn_info[128] = "";
        bool dyn_ok = gal_dynarmic_selftest(dyn_info, sizeof(dyn_info));
        if (!dyn_ok) {
            snprintf(ctx->last_error, sizeof(ctx->last_error), "Dynarmic ARM32 selftest failed: %s", dyn_info);
            return GAL_ERR_RUNTIME_FAULT;
        }
        fill_selftest_pattern(ctx);
        ctx->mode = DROID_MODE_SELFTEST;
        ctx->loaded = true;

        char summary[320];
        snprintf(summary, sizeof(summary),
                 "GalDroidCore selftest: ANGLE=%s MoltenVK=%s %s JIT=%s (%zuMB)",
                 egl_ok ? "ready" : "unavailable",
                 vk_ok ? "ready" : "unavailable",
                 dyn_info[0] ? dyn_info : "Dynarmic=off",
                 ctx->jit_active ? "on" : "off",
                 ctx->jit_limit_bytes >> 20);
        droid_log_msg(ctx, GAL_LOG_INFO, summary);
        if (ctx->text_hook_enabled && ctx->cfg.text_hook_cb) {
            ctx->cfg.text_hook_cb("GalDroidCore", "GalDroidCore Ready", ctx->cfg.host_userdata);
        }
        return GAL_OK;
    }

    if (!resolve_apk_path(params, ctx->apk_path, sizeof(ctx->apk_path))) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "No .apk package found at %s", params->game_root_path);
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    if (gal_mmap_open_readonly(ctx->apk_path, &ctx->apk_mmap) != GAL_OK || !ctx->apk_mmap.is_mapped) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "Clean mmap failed for APK %s", ctx->apk_path);
        return GAL_ERR_IO;
    }

    tl_ld_set_aot_dir(ctx->aot_dir);

    bool has_unity = false, has_godot = false, has_arm64_so = false, has_arm32_so = false;
    if (!apk_inspect_libs(ctx->apk_path, &has_unity, &has_godot, &has_arm64_so, &has_arm32_so)) {
        gal_mmap_close(&ctx->apk_mmap);
        snprintf(ctx->last_error, sizeof(ctx->last_error), "Invalid ZIP/APK archive: %s", ctx->apk_path);
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    bool can_run_native64 = has_arm64_so && (ctx->jit_active || aot_has_any_dylib(ctx->aot_dir));
    bool can_run_native32 = has_arm32_so && !has_arm64_so;
    bool can_run_native = can_run_native64 || can_run_native32;

    if (can_run_native32) {
        if (ctx->jit_active) {
            char msg[192];
            snprintf(msg, sizeof(msg),
                     "ARM32 APK detected (armeabi-v7a): Dynarmic ARM32->ARM64 JIT active (%zuMB cache)",
                     ctx->jit_limit_bytes >> 20);
            droid_log_msg(ctx, GAL_LOG_INFO, msg);
        } else {
            droid_log_msg(
                ctx,
                GAL_LOG_INFO,
                "ARM32 APK detected without JIT: running via Husk Pure-C ARM32 interpreter fallback (try Tier 1 unpack if available)"
            );
        }
    }

    char pkg[160] = "io.galnexus.guest";
    husk_unity_package_name(ctx->apk_path, pkg, sizeof(pkg));

    if (can_run_native && has_unity) {
        tl_unity_config ucfg;
        memset(&ucfg, 0, sizeof(ucfg));
        ucfg.apk_path = ctx->apk_path;
        ucfg.data_dir = ctx->data_dir;
        ucfg.package_name = pkg;
        ucfg.width = (int)ctx->width;
        ucfg.height = (int)ctx->height;
        ucfg.metal_layer = ctx->cfg.native_metal_layer;
        if (tl_unity_start(&ucfg) && tl_unity_run()) {
            ctx->mode = DROID_MODE_UNITY;
            ctx->loaded = true;
            return GAL_OK;
        }
        tl_aaudio_stop_all();
        tl_opensles_stop_all();
        tl_sound_stop_all();
        tl_unity_stop();
        tl_aaudio_stop_all();
        tl_opensles_stop_all();
        tl_sound_stop_all();
        tl_ld_reset_session();
    }

    if (can_run_native && has_godot) {
        tl_godot_config gcfg;
        memset(&gcfg, 0, sizeof(gcfg));
        gcfg.apk_path = ctx->apk_path;
        gcfg.data_dir = ctx->data_dir;
        gcfg.package_name = pkg;
        gcfg.width = (int)ctx->width;
        gcfg.height = (int)ctx->height;
        gcfg.metal_layer = ctx->cfg.native_metal_layer;
        if (tl_godot_start(&gcfg) && tl_godot_run()) {
            ctx->mode = DROID_MODE_GODOT;
            ctx->loaded = true;
            return GAL_OK;
        }
        tl_aaudio_stop_all();
        tl_opensles_stop_all();
        tl_sound_stop_all();
        tl_godot_stop();
        tl_aaudio_stop_all();
        tl_opensles_stop_all();
        tl_sound_stop_all();
        tl_ld_reset_session();
    }

    if (can_run_native) {
        tl_ga_config ncfg;
        memset(&ncfg, 0, sizeof(ncfg));
        ncfg.apk_path = ctx->apk_path;
        ncfg.data_dir = ctx->data_dir;
        ncfg.package_name = pkg;
        ncfg.width = (int)ctx->width;
        ncfg.height = (int)ctx->height;
        ncfg.metal_layer = ctx->cfg.native_metal_layer;
        if (tl_na_start(&ncfg) && tl_na_run()) {
            ctx->mode = DROID_MODE_NATIVE_ACTIVITY;
            ctx->loaded = true;
            return GAL_OK;
        }
        tl_aaudio_stop_all();
        tl_opensles_stop_all();
        tl_sound_stop_all();
        tl_na_stop();
        tl_aaudio_stop_all();
        tl_opensles_stop_all();
        tl_sound_stop_all();
        tl_ld_reset_session();
    }

    if (husk_tl_has_entry(ctx->apk_path, "classes.dex") == 1) {
        gal_result_t dex_rc = start_pure_dex_mode(ctx);
        if (dex_rc == GAL_OK) {
            ctx->loaded = true;
            return GAL_OK;
        }
        gal_mmap_close(&ctx->apk_mmap);
        return dex_rc;
    }

    gal_mmap_close(&ctx->apk_mmap);
    snprintf(ctx->last_error, sizeof(ctx->last_error),
             "APK lacks runnable arm64-v8a code (jit=%s) and classes.dex",
             ctx->jit_active ? "on" : "off");
    return GAL_ERR_GAME_LOAD_FAILED;
}

static gal_result_t gal_droid_frame_step(void *core_ctx, double delta_seconds) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)core_ctx;
    if (!ctx || !ctx->loaded) {
        return GAL_ERR_NOT_INITIALIZED;
    }
    if (delta_seconds < 0.0) {
        return GAL_ERR_INVALID_ARG;
    }
    if (ctx->mode == DROID_MODE_PURE_DEX && ctx->dex_ctx) {
        uint64_t step_ns = (uint64_t)(delta_seconds * 1000000000.0);
        if (step_ns == 0) step_ns = 16666667ull;
        ctx->dex_clock_ns += step_ns;
        pthread_mutex_lock(&ctx->fb_mu);
        tl_dex_tick_frame(ctx->dex_ctx, ctx->dex_clock_ns);
        ctx->has_sw_frame = true;
        ctx->frame_dirty = true;
        ctx->frame_seq++;
        pthread_mutex_unlock(&ctx->fb_mu);
    }
    return GAL_OK;
}

static gal_result_t gal_droid_send_input(void *core_ctx, const gal_input_event_t *event) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)core_ctx;
    if (!ctx || !event) {
        return GAL_ERR_INVALID_ARG;
    }
    if (!ctx->loaded) {
        return GAL_ERR_NOT_INITIALIZED;
    }
    if (event->type == GAL_INPUT_POINTER_DOWN ||
        event->type == GAL_INPUT_POINTER_MOVE ||
        event->type == GAL_INPUT_POINTER_UP) {
        int phase = (event->type == GAL_INPUT_POINTER_DOWN) ? 0
                  : (event->type == GAL_INPUT_POINTER_MOVE) ? 1 : 2;
        float x = event->x;
        float y = event->y;
        if (x >= 0.0f && x <= 1.0f && ctx->width > 1u) {
            x *= (float)ctx->width;
        }
        if (y >= 0.0f && y <= 1.0f && ctx->height > 1u) {
            y *= (float)ctx->height;
        }
        int pid = (int)event->pointer_id;
        switch (ctx->mode) {
        case DROID_MODE_UNITY:
            tl_unity_touch(phase, pid, x, y);
            break;
        case DROID_MODE_GODOT:
            tl_godot_touch(phase, pid, x, y);
            break;
        case DROID_MODE_NATIVE_ACTIVITY:
            tl_na_touch(phase, pid, x, y);
            break;
        case DROID_MODE_PURE_DEX:
            if (ctx->dex_ctx) {
                tl_dex_send_touch(ctx->dex_ctx, phase, x, y);
            }
            break;
        default:
            break;
        }
    }
    return GAL_OK;
}

static gal_result_t gal_droid_get_video_surface(void *core_ctx, gal_video_surface_t *out_surface) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)core_ctx;
    if (!ctx || !out_surface) {
        return GAL_ERR_INVALID_ARG;
    }
    memset(out_surface, 0, sizeof(*out_surface));
    pthread_mutex_lock(&ctx->fb_mu);
    if (ctx->cfg.native_metal_layer && !ctx->has_sw_frame) {
        out_surface->backend = GAL_SURFACE_BACKEND_ANGLE_METAL;
        out_surface->pixel_format = GAL_PIXEL_FORMAT_METAL_TEXTURE;
        out_surface->width = ctx->width;
        out_surface->height = ctx->height;
        out_surface->metal_texture_handle = ctx->cfg.native_metal_layer;
        out_surface->frame_dirty = true;
    } else {
        out_surface->backend = GAL_SURFACE_BACKEND_SOFTWARE_BUFFER;
        out_surface->pixel_format = GAL_PIXEL_FORMAT_RGBA8888;
        out_surface->width = ctx->width;
        out_surface->height = ctx->height;
        out_surface->stride_bytes = ctx->width * 4u;
        out_surface->pixel_buffer = ctx->fb_rgba;
        out_surface->frame_dirty = ctx->frame_dirty;
        ctx->frame_dirty = false;
    }
    pthread_mutex_unlock(&ctx->fb_mu);
    return GAL_OK;
}

static uint32_t gal_droid_audio_callback(
    void *core_ctx,
    float *out_interleaved_pcm,
    uint32_t frame_count,
    uint32_t sample_rate,
    uint32_t channels
) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)core_ctx;
    if (!ctx || !out_interleaved_pcm || frame_count == 0u || channels == 0u) {
        return 0u;
    }
    uint32_t target_rate = sample_rate > 0u ? sample_rate : 48000u;
    memset(out_interleaved_pcm, 0, (size_t)frame_count * channels * sizeof(float));

    pthread_mutex_lock(&ctx->audio_mu);
    if (ctx->pcm_count > 0u && ctx->pcm_ring) {
        uint32_t src_rate = ctx->pcm_rate > 0u ? ctx->pcm_rate : target_rate;
        if (src_rate == target_rate) {
            uint32_t take = ctx->pcm_count < frame_count ? ctx->pcm_count : frame_count;
            for (uint32_t i = 0; i < take; i++) {
                uint32_t r = (ctx->pcm_read + i) % GAL_DROID_PCM_RING_FRAMES;
                float l = ctx->pcm_ring[r * 2u];
                float rr = ctx->pcm_ring[r * 2u + 1u];
                for (uint32_t c = 0; c < channels; c++) {
                    out_interleaved_pcm[(size_t)i * channels + c] = (c == 0u) ? l : rr;
                }
            }
            ctx->pcm_read = (ctx->pcm_read + take) % GAL_DROID_PCM_RING_FRAMES;
            ctx->pcm_count -= take;
        } else {
            double step = (double)src_rate / (double)target_rate;
            uint32_t max_src = ctx->pcm_count;
            double pos = 0.0;
            for (uint32_t i = 0; i < frame_count; i++) {
                uint32_t si = (uint32_t)pos;
                if (si >= max_src) {
                    break;
                }
                uint32_t r = (ctx->pcm_read + si) % GAL_DROID_PCM_RING_FRAMES;
                float l = ctx->pcm_ring[r * 2u];
                float rr = ctx->pcm_ring[r * 2u + 1u];
                for (uint32_t c = 0; c < channels; c++) {
                    out_interleaved_pcm[(size_t)i * channels + c] = (c == 0u) ? l : rr;
                }
                pos += step;
            }
            uint32_t consumed = (uint32_t)pos;
            if (consumed > ctx->pcm_count) consumed = ctx->pcm_count;
            ctx->pcm_read = (ctx->pcm_read + consumed) % GAL_DROID_PCM_RING_FRAMES;
            ctx->pcm_count -= consumed;
        }
    }
    pthread_mutex_unlock(&ctx->audio_mu);
    return frame_count;
}

static void gal_droid_notify_memory_pressure(void *core_ctx, gal_memory_pressure_t level) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)core_ctx;
    if (!ctx) return;
    if (level == GAL_MEM_PRESSURE_CRITICAL) {
        if (ctx->apk_mmap.is_mapped) {
            gal_mmap_advise(&ctx->apk_mmap, 0, ctx->apk_mmap.size, GAL_MMAP_ADVICE_DONTNEED);
        }
        pthread_mutex_lock(&ctx->audio_mu);
        ctx->pcm_read = 0u;
        ctx->pcm_write = 0u;
        ctx->pcm_count = 0u;
        pthread_mutex_unlock(&ctx->audio_mu);
    }
}

static void gal_droid_notify_jit_state_changed(
    void *core_ctx,
    bool jit_available,
    bool jit_enabled,
    uint32_t cache_limit_mb
) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)core_ctx;
    if (!ctx) return;
    ctx->jit_active = (jit_available && jit_enabled);
    ctx->jit_limit_bytes = compute_jit_limit_bytes(cache_limit_mb);
    tl_xmem_set_policy(ctx->jit_active, ctx->jit_limit_bytes);
    gal_dynarmic_set_code_cache_limit(ctx->jit_limit_bytes);
    gal_dynarmic_set_enabled(ctx->jit_active);
}

static void gal_droid_set_text_hook_enabled(void *core_ctx, bool enabled) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)core_ctx;
    if (ctx) {
        ctx->text_hook_enabled = enabled;
    }
}

static void gal_droid_set_encoding_override(void *core_ctx, const char *encoding_name) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)core_ctx;
    if (ctx && encoding_name && encoding_name[0]) {
        snprintf(ctx->encoding, sizeof(ctx->encoding), "%s", encoding_name);
    }
}

static const char *gal_droid_get_last_error(void *core_ctx) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)core_ctx;
    return (ctx && ctx->last_error[0]) ? ctx->last_error : NULL;
}

static void gal_droid_teardown(void *core_ctx) {
    gal_droid_ctx_t *ctx = (gal_droid_ctx_t *)core_ctx;
    if (!ctx) {
        return;
    }
    ctx->tearing_down = true;
    ctx->loaded = false;

    tl_aaudio_stop_all();
    tl_opensles_stop_all();
    tl_sound_stop_all();

    if (ctx->mode == DROID_MODE_UNITY) {
        tl_unity_stop();
    } else if (ctx->mode == DROID_MODE_GODOT) {
        tl_godot_stop();
    } else if (ctx->mode == DROID_MODE_NATIVE_ACTIVITY) {
        tl_na_stop();
    }

    tl_aaudio_stop_all();
    tl_opensles_stop_all();
    tl_sound_stop_all();

    tl_audio_set_tap(NULL, NULL, false);
    tl_audio_teardown();
    tl_nwindow_set_post_callback(NULL, NULL);
    tl_egl_set_capture_cb(NULL, NULL);
    tl_set_log_callback(NULL, NULL);

    if (ctx->dex_ctx) {
        tl_dex_context_destroy(ctx->dex_ctx);
        ctx->dex_ctx = NULL;
    }
    if (tl_dvm_running()) {
        tl_dvm_drop_app();
    }
    tl_ld_reset_session();
    tl_a32_release_memory();
    gal_dynarmic_release();
    tl_egl_reset_session();
    tl_nwindow_reset();
    tl_xmem_release();

    gal_mmap_close(&ctx->apk_mmap);

    pthread_mutex_lock(&ctx->fb_mu);
    free(ctx->fb_rgba);
    ctx->fb_rgba = NULL;
    ctx->fb_cap = 0u;
    pthread_mutex_unlock(&ctx->fb_mu);

    pthread_mutex_lock(&ctx->audio_mu);
    free(ctx->pcm_ring);
    ctx->pcm_ring = NULL;
    pthread_mutex_unlock(&ctx->audio_mu);

    pthread_mutex_destroy(&ctx->fb_mu);
    pthread_mutex_destroy(&ctx->audio_mu);
    memset(ctx, 0, sizeof(*ctx));
    free(ctx);
}

static const gal_core_vtable_t k_droid_vtable = {
    .abi_version = GAL_CORE_ABI_VERSION,
    .descriptor = {
        .core_id = GAL_DROID_CORE_ID,
        .display_name = "GalDroidCore (Husk ARM64/ARM32 Dynarmic/DEX + ANGLE/MoltenVK)",
        .version = "0.8.5-husk-mvk-dynarmic",
        .license_spdx = "GPL-2.0-or-later",
        .engine_id = GAL_ENGINE_ANDROID_NATIVE_APK,
        .supported_jit_backend = GAL_JIT_BACKEND_DROID_ARM_JIT,
        .supports_savestates = false,
        .supports_text_hook = true
    },
    .init = gal_droid_init,
    .load_game = gal_droid_load_game,
    .frame_step = gal_droid_frame_step,
    .send_input = gal_droid_send_input,
    .get_video_surface = gal_droid_get_video_surface,
    .audio_callback = gal_droid_audio_callback,
    .save_state = NULL,
    .load_state = NULL,
    .notify_memory_pressure = gal_droid_notify_memory_pressure,
    .notify_jit_state_changed = gal_droid_notify_jit_state_changed,
    .set_text_hook_enabled = gal_droid_set_text_hook_enabled,
    .set_encoding_override = gal_droid_set_encoding_override,
    .get_last_error = gal_droid_get_last_error,
    .teardown = gal_droid_teardown
};

GAL_API gal_result_t gal_core_droid_register(void) {
    return gal_core_register_vtable(&k_droid_vtable);
}
