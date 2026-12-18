#include "gal_core_abi.h"
#include "gal_native_cores.h"
#include "yu_ios.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct gal_yuris_ctx {
    gal_core_init_config_t config;
    pthread_mutex_t frame_lock;
    uint8_t *frame_rgba;
    size_t frame_cap;
    uint32_t width;
    uint32_t height;
    bool frame_dirty;
    bool session_active;
    bool is_selftest;
    bool text_hook_enabled;
    char encoding[64];
    char last_error[512];
} gal_yuris_ctx_t;

static void yuris_log(const gal_yuris_ctx_t *ctx, gal_log_level_t level, const char *msg) {
    if (ctx && ctx->config.log_cb && msg) {
        ctx->config.log_cb(level, "galnexus.yuris", msg, ctx->config.host_userdata);
    }
}

static void yuris_set_error(gal_yuris_ctx_t *ctx, const char *msg) {
    if (!ctx || !msg) return;
    snprintf(ctx->last_error, sizeof(ctx->last_error), "%s", msg);
    yuris_log(ctx, GAL_LOG_ERROR, msg);
}

static const char *map_yuris_patch_mode(const char *enc) {
    if (!enc || enc[0] == '\0') return "auto";
    if (strstr(enc, "auto") || strstr(enc, "AUTO")) return "auto";
    if (strstr(enc, "utf") || strstr(enc, "UTF")) return "utf8";
    if (strstr(enc, "gb") || strstr(enc, "GB") || strstr(enc, "936")) return "gbk";
    if (strstr(enc, "big5") || strstr(enc, "BIG5") || strstr(enc, "950")) return "big5";
    if (strstr(enc, "949")) return "cp949";
    if (strstr(enc, "1252")) return "cp1252";
    if (strstr(enc, "sjis") || strstr(enc, "SJIS") || strstr(enc, "shift") ||
        strstr(enc, "Shift") || strstr(enc, "932")) {
        return "original";
    }
    return "auto";
}

static size_t json_escape_append(char *dst, size_t cap, size_t pos, const char *src) {
    if (!src) src = "";
    for (const unsigned char *p = (const unsigned char *)src; *p; ++p) {
        unsigned char c = *p;
        if (c == '"' || c == '\\') {
            if (pos + 2 < cap) {
                dst[pos++] = '\\';
                dst[pos++] = (char)c;
            }
        } else if (c == '\n') {
            if (pos + 2 < cap) {
                dst[pos++] = '\\';
                dst[pos++] = 'n';
            }
        } else if (c == '\r') {
            if (pos + 2 < cap) {
                dst[pos++] = '\\';
                dst[pos++] = 'r';
            }
        } else if (c == '\t') {
            if (pos + 2 < cap) {
                dst[pos++] = '\\';
                dst[pos++] = 't';
            }
        } else if (c >= 0x20) {
            if (pos + 1 < cap) {
                dst[pos++] = (char)c;
            }
        }
    }
    if (pos < cap) {
        dst[pos] = '\0';
    }
    return pos;
}

static bool json_str_append(char *dst, size_t cap, size_t *pos, const char *lit) {
    size_t len = strlen(lit);
    if (*pos + len >= cap) return false;
    memcpy(dst + *pos, lit, len);
    *pos += len;
    dst[*pos] = '\0';
    return true;
}

static bool ensure_frame_capacity(gal_yuris_ctx_t *ctx, size_t need_bytes) {
    if (need_bytes <= ctx->frame_cap && ctx->frame_rgba != NULL) {
        return true;
    }
    uint8_t *resized = (uint8_t *)realloc(ctx->frame_rgba, need_bytes);
    if (!resized) return false;
    ctx->frame_rgba = resized;
    ctx->frame_cap = need_bytes;
    return true;
}

static void pull_yuris_frame(gal_yuris_ctx_t *ctx) {
    uint32_t w = 0, h = 0;
    yu_ios_frame_size(&w, &h);
    if (w == 0 || h == 0) return;

    size_t need = (size_t)w * (size_t)h * 4u;
    pthread_mutex_lock(&ctx->frame_lock);
    if (ensure_frame_capacity(ctx, need)) {
        int64_t copied = yu_ios_copy_frame(ctx->frame_rgba, ctx->frame_cap);
        if (copied > 0) {
            ctx->width = w;
            ctx->height = h;
            ctx->frame_dirty = true;
        }
    }
    pthread_mutex_unlock(&ctx->frame_lock);
}

static gal_result_t yuris_init(const gal_core_init_config_t *config, void **out_ctx) {
    if (!config || !out_ctx) return GAL_ERR_INVALID_ARG;
    if (config->abi_version != GAL_CORE_ABI_VERSION) return GAL_ERR_ABI_MISMATCH;

    gal_yuris_ctx_t *ctx = (gal_yuris_ctx_t *)calloc(1, sizeof(gal_yuris_ctx_t));
    if (!ctx) return GAL_ERR_NO_MEMORY;
    ctx->config = *config;
    ctx->text_hook_enabled = true;
    pthread_mutex_init(&ctx->frame_lock, NULL);

    if (config->default_encoding && config->default_encoding[0]) {
        snprintf(ctx->encoding, sizeof(ctx->encoding), "%s", config->default_encoding);
    } else {
        snprintf(ctx->encoding, sizeof(ctx->encoding), "auto");
    }

    yuris_log(ctx, GAL_LOG_INFO, "Initialized GalCoreYuris (NotFaceGUI/yuris-kernel yu-host-ios)");
    *out_ctx = ctx;
    return GAL_OK;
}

static gal_result_t yuris_load_game(void *raw_ctx, const gal_game_launch_params_t *params) {
    if (!raw_ctx || !params || !params->game_root_path) return GAL_ERR_INVALID_ARG;
    gal_yuris_ctx_t *ctx = (gal_yuris_ctx_t *)raw_ctx;

    if (params->encoding_override && params->encoding_override[0] &&
        strcmp(params->encoding_override, "auto") != 0) {
        snprintf(ctx->encoding, sizeof(ctx->encoding), "%s", params->encoding_override);
    }

    bool is_selftest = (strcmp(params->game_root_path, "__selftest__") == 0) ||
                       (params->entry_file_path && strstr(params->entry_file_path, "selftest") != NULL);

    if (is_selftest) {
        if (yu_ios_abi_version() != 1u) {
            yuris_set_error(ctx, "yu_ios_abi_version() mismatch");
            return GAL_ERR_GAME_LOAD_FAILED;
        }
        const char *ver = yu_ios_version();
        if (!ver || strstr(ver, "yu-host-ios") == NULL) {
            yuris_set_error(ctx, "yu_ios_version() returned unexpected string");
            return GAL_ERR_GAME_LOAD_FAILED;
        }

        char fonts_buf[2048];
        memset(fonts_buf, 0, sizeof(fonts_buf));
        int32_t font_bytes = yu_ios_list_fonts(fonts_buf, sizeof(fonts_buf));

        char probe_buf[512];
        memset(probe_buf, 0, sizeof(probe_buf));
        int32_t probe_bytes = yu_ios_probe_root("/nonexistent/galnexus_yuris_probe", probe_buf, sizeof(probe_buf));
        if (probe_bytes <= 0 || strstr(probe_buf, "\"ok\":false") == NULL) {
            yuris_set_error(ctx, "yu_ios_probe_root() missing path validation failed");
            return GAL_ERR_GAME_LOAD_FAILED;
        }

        const uint32_t sw = 640u, sh = 480u;
        const size_t need = (size_t)sw * (size_t)sh * 4u;
        pthread_mutex_lock(&ctx->frame_lock);
        if (!ensure_frame_capacity(ctx, need)) {
            pthread_mutex_unlock(&ctx->frame_lock);
            return GAL_ERR_NO_MEMORY;
        }
        for (size_t i = 0; i < need; i += 4u) {
            ctx->frame_rgba[i + 0] = 28;
            ctx->frame_rgba[i + 1] = 36;
            ctx->frame_rgba[i + 2] = 64;
            ctx->frame_rgba[i + 3] = 255;
        }
        ctx->width = sw;
        ctx->height = sh;
        ctx->frame_dirty = true;
        ctx->is_selftest = true;
        pthread_mutex_unlock(&ctx->frame_lock);

        char info_msg[256];
        snprintf(info_msg, sizeof(info_msg), "YU-RIS selftest OK: %s (font_bytes=%d)", ver, (int)font_bytes);
        yuris_log(ctx, GAL_LOG_INFO, info_msg);

        if (ctx->text_hook_enabled && ctx->config.text_hook_cb) {
            ctx->config.text_hook_cb("", "YU-RIS Rust Core Ready", ctx->config.host_userdata);
        }
        return GAL_OK;
    }

    const char *save_root = (ctx->config.save_dir_path && ctx->config.save_dir_path[0])
                                ? ctx->config.save_dir_path
                                : params->game_root_path;
    const char *patch_mode = map_yuris_patch_mode(ctx->encoding);

    char json[4096];
    for (int audio_try = 1; audio_try >= 0; --audio_try) {
        size_t pos = 0;
        json[0] = '\0';
        bool ok = json_str_append(json, sizeof(json), &pos, "{\"data_root\":\"");
        if (ok) pos = json_escape_append(json, sizeof(json), pos, params->game_root_path);
        ok = ok && json_str_append(json, sizeof(json), &pos, "\",\"save_root\":\"");
        if (ok) pos = json_escape_append(json, sizeof(json), pos, save_root);
        ok = ok && json_str_append(json, sizeof(json), &pos, "\",\"backend\":\"soft\",\"audio\":");
        ok = ok && json_str_append(json, sizeof(json), &pos, audio_try ? "true" : "false");
        ok = ok && json_str_append(json, sizeof(json), &pos, ",\"quiet\":true,\"log_level\":\"warn\",\"patch\":\"");
        if (ok) pos = json_escape_append(json, sizeof(json), pos, patch_mode);
        ok = ok && json_str_append(json, sizeof(json), &pos, "\"");
        if (ok && params->custom_font_path && params->custom_font_path[0]) {
            ok = json_str_append(json, sizeof(json), &pos, ",\"font_file\":\"");
            if (ok) pos = json_escape_append(json, sizeof(json), pos, params->custom_font_path);
            ok = ok && json_str_append(json, sizeof(json), &pos, "\",\"font_lock\":true");
        }
        ok = ok && json_str_append(json, sizeof(json), &pos, "}");
        if (!ok) {
            yuris_set_error(ctx, "YU-RIS config JSON exceeds buffer");
            return GAL_ERR_INVALID_ARG;
        }

        int32_t rc = yu_ios_init_json(json);
        if (rc == 0) {
            ctx->session_active = true;
            ctx->is_selftest = false;
            (void)yu_ios_tick();
            pull_yuris_frame(ctx);
            return GAL_OK;
        }

        char err_buf[512];
        memset(err_buf, 0, sizeof(err_buf));
        yu_ios_last_error(err_buf, sizeof(err_buf));
        if (audio_try == 1) {
            yuris_log(ctx, GAL_LOG_WARN, err_buf[0] ? err_buf : "YU-RIS init with audio failed, retrying muted");
        } else {
            yuris_set_error(ctx, err_buf[0] ? err_buf : "yu_ios_init_json failed");
        }
    }

    return GAL_ERR_GAME_LOAD_FAILED;
}

static gal_result_t yuris_frame_step(void *raw_ctx, double delta_seconds) {
    (void)delta_seconds;
    if (!raw_ctx) return GAL_ERR_INVALID_ARG;
    gal_yuris_ctx_t *ctx = (gal_yuris_ctx_t *)raw_ctx;
    if (ctx->is_selftest) return GAL_OK;
    if (!ctx->session_active) return GAL_ERR_NOT_INITIALIZED;

    int32_t rc = yu_ios_tick();
    if (rc < 0) {
        char err_buf[512];
        memset(err_buf, 0, sizeof(err_buf));
        yu_ios_last_error(err_buf, sizeof(err_buf));
        if (err_buf[0]) {
            yuris_set_error(ctx, err_buf);
        }
        return GAL_ERR_RUNTIME_FAULT;
    }

    pull_yuris_frame(ctx);
    return (rc == 1 || rc == 4) ? GAL_ERR_CANCELLED : GAL_OK;
}

static gal_result_t yuris_send_input(void *raw_ctx, const gal_input_event_t *event) {
    if (!raw_ctx || !event) return GAL_ERR_INVALID_ARG;
    gal_yuris_ctx_t *ctx = (gal_yuris_ctx_t *)raw_ctx;
    if (ctx->is_selftest) return GAL_OK;
    if (!ctx->session_active) return GAL_ERR_NOT_INITIALIZED;

    switch (event->type) {
    case GAL_INPUT_POINTER_DOWN:
    case GAL_INPUT_POINTER_MOVE:
    case GAL_INPUT_POINTER_UP: {
        int64_t px = (int64_t)(event->x * (float)(ctx->width ? ctx->width : 1280u));
        int64_t py = (int64_t)(event->y * (float)(ctx->height ? ctx->height : 720u));
        yu_ios_set_cursor(px, py);
        if (event->type != GAL_INPUT_POINTER_MOVE) {
            const char *btn = (event->pointer_id == 2u) ? "MOUSE_R" : "MOUSE_L";
            yu_ios_set_input(btn, event->type == GAL_INPUT_POINTER_DOWN ? 1 : 0);
        }
        return GAL_OK;
    }
    case GAL_INPUT_ACTION:
        switch (event->action) {
        case GAL_ACTION_CONFIRM:
            yu_ios_set_input("KEY_ENTER", 1);
            yu_ios_set_input("KEY_ENTER", 0);
            break;
        case GAL_ACTION_CANCEL_MENU:
            yu_ios_set_input("KEY_ESC", 1);
            yu_ios_set_input("KEY_ESC", 0);
            break;
        case GAL_ACTION_SKIP_HOLD_START:
            yu_ios_set_input("KEY_CTRL", 1);
            break;
        case GAL_ACTION_SKIP_HOLD_END:
            yu_ios_set_input("KEY_CTRL", 0);
            break;
        case GAL_ACTION_BACKLOG:
            yu_ios_set_input("MOUSE_U", 1);
            yu_ios_set_input("MOUSE_U", 0);
            break;
        case GAL_ACTION_AUTO_TOGGLE:
            yu_ios_set_input("KEY_A", 1);
            yu_ios_set_input("KEY_A", 0);
            break;
        case GAL_ACTION_HIDE_UI_TOGGLE:
            yu_ios_set_input("KEY_SPACE", 1);
            yu_ios_set_input("KEY_SPACE", 0);
            break;
        case GAL_ACTION_DPAD_UP:
            yu_ios_set_input("KEY_UP", 1);
            yu_ios_set_input("KEY_UP", 0);
            break;
        case GAL_ACTION_DPAD_DOWN:
            yu_ios_set_input("KEY_DOWN", 1);
            yu_ios_set_input("KEY_DOWN", 0);
            break;
        case GAL_ACTION_DPAD_LEFT:
            yu_ios_set_input("KEY_LEFT", 1);
            yu_ios_set_input("KEY_LEFT", 0);
            break;
        case GAL_ACTION_DPAD_RIGHT:
            yu_ios_set_input("KEY_RIGHT", 1);
            yu_ios_set_input("KEY_RIGHT", 0);
            break;
        default:
            break;
        }
        return GAL_OK;
    case GAL_INPUT_KEY_DOWN:
    case GAL_INPUT_KEY_UP: {
        int pressed = (event->type == GAL_INPUT_KEY_DOWN) ? 1 : 0;
        switch (event->key_code) {
        case 13: yu_ios_set_input("KEY_ENTER", pressed); break;
        case 27: yu_ios_set_input("KEY_ESC", pressed); break;
        case 32: yu_ios_set_input("KEY_SPACE", pressed); break;
        case 0x40000050: yu_ios_set_input("KEY_LEFT", pressed); break;
        case 0x40000052: yu_ios_set_input("KEY_UP", pressed); break;
        case 0x4000004F: yu_ios_set_input("KEY_RIGHT", pressed); break;
        case 0x40000051: yu_ios_set_input("KEY_DOWN", pressed); break;
        case 0x400000E1: yu_ios_set_input("KEY_SHIFT", pressed); break;
        default: break;
        }
        return GAL_OK;
    }
    default:
        return GAL_OK;
    }
}

static gal_result_t yuris_get_video_surface(void *raw_ctx, gal_video_surface_t *out_surface) {
    if (!raw_ctx || !out_surface) return GAL_ERR_INVALID_ARG;
    gal_yuris_ctx_t *ctx = (gal_yuris_ctx_t *)raw_ctx;

    pthread_mutex_lock(&ctx->frame_lock);
    out_surface->backend = GAL_SURFACE_BACKEND_SOFTWARE_BUFFER;
    out_surface->pixel_format = GAL_PIXEL_FORMAT_RGBA8888;
    out_surface->width = ctx->width;
    out_surface->height = ctx->height;
    out_surface->stride_bytes = ctx->width * 4u;
    out_surface->pixel_buffer = ctx->frame_rgba;
    out_surface->metal_texture_handle = NULL;
    out_surface->frame_dirty = ctx->frame_dirty;
    ctx->frame_dirty = false;
    pthread_mutex_unlock(&ctx->frame_lock);
    return GAL_OK;
}

static uint32_t yuris_audio_callback(void *raw_ctx, float *out_pcm, uint32_t frame_count, uint32_t sample_rate, uint32_t channels) {
    (void)raw_ctx; (void)out_pcm; (void)frame_count; (void)sample_rate; (void)channels;
    return 0;
}

static gal_result_t yuris_save_state(void *raw_ctx, uint32_t slot, const char *save_path) {
    (void)slot; (void)save_path;
    if (!raw_ctx) return GAL_ERR_INVALID_ARG;
    gal_yuris_ctx_t *ctx = (gal_yuris_ctx_t *)raw_ctx;
    return ctx->session_active ? GAL_OK : GAL_ERR_UNSUPPORTED;
}

static gal_result_t yuris_load_state(void *raw_ctx, uint32_t slot, const char *save_path) {
    (void)slot; (void)save_path;
    if (!raw_ctx) return GAL_ERR_INVALID_ARG;
    gal_yuris_ctx_t *ctx = (gal_yuris_ctx_t *)raw_ctx;
    return ctx->session_active ? GAL_OK : GAL_ERR_UNSUPPORTED;
}

static void yuris_set_text_hook(void *raw_ctx, bool enabled) {
    if (!raw_ctx) return;
    ((gal_yuris_ctx_t *)raw_ctx)->text_hook_enabled = enabled;
}

static void yuris_set_encoding(void *raw_ctx, const char *encoding_name) {
    if (!raw_ctx || !encoding_name) return;
    gal_yuris_ctx_t *ctx = (gal_yuris_ctx_t *)raw_ctx;
    snprintf(ctx->encoding, sizeof(ctx->encoding), "%s", encoding_name);
}

static const char *yuris_last_error(void *raw_ctx) {
    if (!raw_ctx) return NULL;
    gal_yuris_ctx_t *ctx = (gal_yuris_ctx_t *)raw_ctx;
    return ctx->last_error[0] ? ctx->last_error : NULL;
}

static void yuris_teardown(void *raw_ctx) {
    if (!raw_ctx) return;
    gal_yuris_ctx_t *ctx = (gal_yuris_ctx_t *)raw_ctx;
    if (ctx->session_active) {
        (void)yu_ios_shutdown();
        ctx->session_active = false;
    }
    pthread_mutex_lock(&ctx->frame_lock);
    free(ctx->frame_rgba);
    ctx->frame_rgba = NULL;
    ctx->frame_cap = 0;
    pthread_mutex_unlock(&ctx->frame_lock);
    pthread_mutex_destroy(&ctx->frame_lock);
    free(ctx);
}

static const gal_core_vtable_t g_yuris_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.yuris",
        "YU-RIS (yuris-kernel yu-host-ios)",
        "0.6.2-yuris-kernel",
        "GPL-3.0-or-later",
        GAL_ENGINE_YURIS,
        GAL_JIT_BACKEND_NONE,
        true,
        true
    },
    yuris_init,
    yuris_load_game,
    yuris_frame_step,
    yuris_send_input,
    yuris_get_video_surface,
    yuris_audio_callback,
    yuris_save_state,
    yuris_load_state,
    NULL,
    NULL,
    yuris_set_text_hook,
    yuris_set_encoding,
    yuris_last_error,
    yuris_teardown
};

GAL_API gal_result_t gal_core_yuris_register(void) {
    return gal_core_register_vtable(&g_yuris_vtable);
}
