#if !defined(_DEFAULT_SOURCE)
#define _DEFAULT_SOURCE
#endif

#include "gal_core_abi.h"
#include "gal_native_cores.h"

#include "audio.h"
#include "cs2.h"
#include "files.h"
#include "kcs.h"
#include "layout.h"
#include "paint.h"
#include "pictures.h"
#include "render.h"
#include "scene.h"
#include "startup.h"
#include "system.h"
#include "text.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>

#define GAL_CS2_AUDIO_RATE 44100
#define GAL_CS2_PATH_MAX   2048

typedef struct GalCS2Context {
    gal_core_init_config_t config;
    gal_game_launch_params_t params;

    char game_root[GAL_CS2_PATH_MAX];
    char save_dir[GAL_CS2_PATH_MAX];
    char cache_dir[GAL_CS2_PATH_MAX];
    char selftest_dir[GAL_CS2_PATH_MAX];
    char last_error[1024];
    char last_speaker[256];
    char last_dialogue[2048];

    cs2_files *files;
    cs2_startup *startup;
    cs2_pictures *pictures;
    cs2_audio *audio;
    cs2_kcs *kcs;
    cs2_system *system;
    cs2_render *render;
    cs2_text *text_fmt;
    cs2_scene *scene;

    bool loaded;
    bool selftest_mode;
    bool kcs_mode;
    bool text_hook_enabled;

    pthread_mutex_t frame_mutex;
    uint32_t *canvas;
    size_t canvas_pixels;
    uint32_t width;
    uint32_t height;
    bool frame_dirty;
} GalCS2Context;

static pthread_mutex_t g_cs2_log_mutex = PTHREAD_MUTEX_INITIALIZER;
static GalCS2Context *g_cs2_log_owner = NULL;

static void cs2_host_log(GalCS2Context *ctx, gal_log_level_t lvl, const char *fmt, ...) {
    if (!ctx || !ctx->config.log_cb) {
        return;
    }
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    ctx->config.log_cb(lvl, "galnexus.catsystem2", buf, ctx->config.host_userdata);
}

static void cs2_log_bridge(const char *line, void *context) {
    GalCS2Context *ctx = (GalCS2Context *)context;
    if (ctx && ctx->config.log_cb && line) {
        ctx->config.log_cb(GAL_LOG_INFO, "galnexus.catsystem2", line, ctx->config.host_userdata);
    }
}

static void cs2_emit_text_hook(GalCS2Context *ctx, const char *speaker, const char *text) {
    if (!ctx || !ctx->text_hook_enabled || !ctx->config.text_hook_cb || !text || !text[0]) {
        return;
    }
    const char *spk = speaker ? speaker : "";
    if (strcmp(ctx->last_dialogue, text) == 0 && strcmp(ctx->last_speaker, spk) == 0) {
        return;
    }
    snprintf(ctx->last_speaker, sizeof(ctx->last_speaker), "%s", spk);
    snprintf(ctx->last_dialogue, sizeof(ctx->last_dialogue), "%s", text);
    ctx->config.text_hook_cb(spk, text, ctx->config.host_userdata);
}

static bool path_is_dir(const char *path) {
    struct stat st;
    return path && path[0] && stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}

static bool path_is_file(const char *path) {
    struct stat st;
    return path && path[0] && stat(path, &st) == 0 && S_ISREG(st.st_mode);
}

static void trim_trailing_slash(char *path) {
    size_t len = strlen(path);
    while (len > 1 && (path[len - 1] == '/' || path[len - 1] == '\\')) {
        path[--len] = '\0';
    }
}

static void ensure_dir_recursive(const char *dir) {
    char tmp[GAL_CS2_PATH_MAX];
    size_t len;
    if (!dir || !dir[0]) return;
    snprintf(tmp, sizeof(tmp), "%s", dir);
    len = strlen(tmp);
    while (len > 1 && tmp[len - 1] == '/') {
        tmp[--len] = '\0';
    }
    for (char *p = tmp + 1; *p; ++p) {
        if (*p == '/') {
            *p = '\0';
            mkdir(tmp, 0755);
            *p = '/';
        }
    }
    mkdir(tmp, 0755);
}

static int ends_with_icase(const char *str, const char *suffix) {
    if (!str || !suffix) return 0;
    size_t slen = strlen(str);
    size_t xlen = strlen(suffix);
    if (slen < xlen) return 0;
    return strcasecmp(str + slen - xlen, suffix) == 0;
}

static int find_first_cst_script(cs2_files *files, const char *dir_root, char *out, size_t out_sz) {
    cs2_kif *arc = files ? cs2_files_archive(files, "scene.int") : NULL;
    if (arc) {
        const char *best = NULL;
        size_t count = cs2_kif_count(arc);
        for (size_t i = 0; i < count; ++i) {
            const char *name = cs2_kif_name(arc, i);
            if (!ends_with_icase(name, ".cst")) continue;
            if (!best || strcmp(name, best) < 0) {
                best = name;
            }
        }
        if (best) {
            snprintf(out, out_sz, "scene.int/%s", best);
            return 0;
        }
    }
    if (dir_root && path_is_dir(dir_root)) {
        char scene_sub[GAL_CS2_PATH_MAX];
        snprintf(scene_sub, sizeof(scene_sub), "%s/scene", dir_root);
        const char *search_dir = path_is_dir(scene_sub) ? scene_sub : dir_root;
        DIR *d = opendir(search_dir);
        if (d) {
            struct dirent *ent;
            while ((ent = readdir(d)) != NULL) {
                if (ends_with_icase(ent->d_name, ".cst")) {
                    if (search_dir == scene_sub) {
                        snprintf(out, out_sz, "scene.int/%s", ent->d_name);
                    } else {
                        snprintf(out, out_sz, "%s", ent->d_name);
                    }
                    closedir(d);
                    return 0;
                }
            }
            closedir(d);
        }
    }
    return -1;
}

static bool alloc_canvas(GalCS2Context *ctx, uint32_t w, uint32_t h) {
    size_t count = (size_t)w * (size_t)h;
    pthread_mutex_lock(&ctx->frame_mutex);
    if (count > ctx->canvas_pixels) {
        uint32_t *grown = (uint32_t *)realloc(ctx->canvas, count * sizeof(uint32_t));
        if (!grown) {
            pthread_mutex_unlock(&ctx->frame_mutex);
            return false;
        }
        ctx->canvas = grown;
        ctx->canvas_pixels = count;
    }
    for (size_t i = 0; i < count; ++i) {
        ctx->canvas[i] = 0xFF000000u;
    }
    ctx->width = w;
    ctx->height = h;
    ctx->frame_dirty = true;
    pthread_mutex_unlock(&ctx->frame_mutex);
    return true;
}

static void render_current_canvas(GalCS2Context *ctx) {
    if (!ctx || !ctx->canvas || ctx->width == 0 || ctx->height == 0) {
        return;
    }
    const int w = (int)ctx->width;
    const int h = (int)ctx->height;
    const size_t total = (size_t)ctx->width * (size_t)ctx->height;

    pthread_mutex_lock(&ctx->frame_mutex);
    if (ctx->kcs_mode && ctx->system) {
        const cs2_scene *scenario = cs2_system_scenario(ctx->system);
        if (ctx->render && scenario) {
            const uint32_t *drawn = cs2_render_frame(ctx->render, scenario, NULL);
            if (drawn) {
                memcpy(ctx->canvas, drawn, total * sizeof(uint32_t));
            }
            const char *spk = cs2_scene_speaker(scenario);
            const char *txt = cs2_scene_text(scenario);
            if (txt && txt[0]) {
                cs2_emit_text_hook(ctx, spk, txt);
            }
        } else {
            for (size_t i = 0; i < total; ++i) {
                ctx->canvas[i] = 0xFF000000u;
            }
        }
        cs2_system_draw(ctx->system, ctx->canvas, w, h);
    } else if (ctx->scene && ctx->render) {
        const uint32_t *drawn = cs2_render_frame(ctx->render, ctx->scene, NULL);
        if (drawn) {
            memcpy(ctx->canvas, drawn, total * sizeof(uint32_t));
        }
        const char *spk = cs2_scene_speaker(ctx->scene);
        const char *txt = cs2_scene_text(ctx->scene);
        if (txt && txt[0]) {
            cs2_emit_text_hook(ctx, spk, txt);
        }
    }
    for (size_t i = 0; i < total; ++i) {
        ctx->canvas[i] |= 0xFF000000u;
    }
    ctx->frame_dirty = true;
    pthread_mutex_unlock(&ctx->frame_mutex);
}

static gal_result_t run_catsystem2_selftest(GalCS2Context *ctx) {
    snprintf(ctx->selftest_dir, sizeof(ctx->selftest_dir), "%s/cs2_selftest", ctx->cache_dir);
    ensure_dir_recursive(ctx->selftest_dir);

    char xml_path[GAL_CS2_PATH_MAX];
    snprintf(xml_path, sizeof(xml_path), "%s/startup.xml", ctx->selftest_dir);
    FILE *fp = fopen(xml_path, "wb");
    if (!fp) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "CatSystem2 __selftest__ failed to write startup.xml");
        return GAL_ERR_IO;
    }
    const char *xml_body =
        "<?xml version=\"1.0\" encoding=\"Shift_JIS\"?>\n"
        "<STARTUP>\n"
        "  <SCREEN><width>640</width><height>480</height></SCREEN>\n"
        "  <SCRIPT><start>main.kcs</start></SCRIPT>\n"
        "</STARTUP>\n";
    fwrite(xml_body, 1, strlen(xml_body), fp);
    fclose(fp);

    ctx->files = cs2_files_open(ctx->selftest_dir);
    if (!ctx->files) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "cs2_files_open failed: %s", cs2_error());
        return GAL_ERR_RUNTIME_FAULT;
    }

    cs2_bytes doc = {NULL, 0};
    if (cs2_files_read(ctx->files, "startup.xml", &doc) != 0) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "cs2_files_read(startup.xml) failed: %s", cs2_error());
        return GAL_ERR_RUNTIME_FAULT;
    }
    ctx->startup = cs2_startup_parse(doc.data, doc.size);
    cs2_bytes_free(&doc);
    if (!ctx->startup) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "cs2_startup_parse failed: %s", cs2_error());
        return GAL_ERR_RUNTIME_FAULT;
    }

    int parsed_w = cs2_startup_number(ctx->startup, "SCREEN/width", 0);
    int parsed_h = cs2_startup_number(ctx->startup, "SCREEN/height", 0);
    if (parsed_w != 640 || parsed_h != 480) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "startup.xml SCREEN parse mismatch (%dx%d)", parsed_w, parsed_h);
        return GAL_ERR_RUNTIME_FAULT;
    }

    ctx->pictures = cs2_pictures_new(ctx->files, 0);
    ctx->audio = cs2_audio_new(ctx->files, GAL_CS2_AUDIO_RATE);
    ctx->system = cs2_system_new(ctx->files, ctx->pictures, parsed_w, parsed_h);
    if (!ctx->pictures || !ctx->audio || !ctx->system) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "CatSystem2 subsystem creation failed: %s", cs2_error());
        return GAL_ERR_RUNTIME_FAULT;
    }
    cs2_system_set_audio(ctx->system, ctx->audio);
    cs2_system_set_save_folder(ctx->system, ctx->save_dir);

    int16_t mix_probe[128 * 2];
    memset(mix_probe, 0, sizeof(mix_probe));
    cs2_audio_mix(ctx->audio, mix_probe, 128);

    if (!alloc_canvas(ctx, (uint32_t)parsed_w, (uint32_t)parsed_h)) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "CatSystem2 canvas allocation failed");
        return GAL_ERR_NO_MEMORY;
    }

    pthread_mutex_lock(&ctx->frame_mutex);
    cs2_paint_fill(ctx->canvas, parsed_w, parsed_h, 0, 0, parsed_w, parsed_h, 0xFF1A2844u);
    cs2_paint_fill(ctx->canvas, parsed_w, parsed_h, 40, 350, parsed_w - 80, 96, 0xFF284878u);
    cs2_system_draw(ctx->system, ctx->canvas, parsed_w, parsed_h);
    for (size_t i = 0; i < (size_t)parsed_w * (size_t)parsed_h; ++i) {
        ctx->canvas[i] |= 0xFF000000u;
    }
    ctx->frame_dirty = true;
    pthread_mutex_unlock(&ctx->frame_mutex);

    ctx->selftest_mode = true;
    ctx->loaded = true;
    cs2_emit_text_hook(ctx, "CatSystem2", "CatSystem2 C11 Core Ready");
    cs2_host_log(ctx, GAL_LOG_INFO, "CatSystem2 __selftest__ passed (%dx%d BGRA8888 + audio + startup.xml)", parsed_w, parsed_h);
    return GAL_OK;
}

/* ---- GalCoreABI vtable implementation ---- */
static gal_result_t cs2_core_init(const gal_core_init_config_t *config, void **out_core_ctx) {
    if (!config || !out_core_ctx) {
        return GAL_ERR_INVALID_ARG;
    }
    GalCS2Context *ctx = (GalCS2Context *)calloc(1, sizeof(GalCS2Context));
    if (!ctx) {
        return GAL_ERR_NO_MEMORY;
    }
    ctx->config = *config;
    ctx->text_hook_enabled = true;
    pthread_mutex_init(&ctx->frame_mutex, NULL);

    if (config->save_dir_path && config->save_dir_path[0]) {
        snprintf(ctx->save_dir, sizeof(ctx->save_dir), "%s", config->save_dir_path);
        trim_trailing_slash(ctx->save_dir);
    } else {
        snprintf(ctx->save_dir, sizeof(ctx->save_dir), "/tmp/galnexus_cs2_saves");
    }
    if (config->cache_dir_path && config->cache_dir_path[0]) {
        snprintf(ctx->cache_dir, sizeof(ctx->cache_dir), "%s", config->cache_dir_path);
        trim_trailing_slash(ctx->cache_dir);
    } else {
        snprintf(ctx->cache_dir, sizeof(ctx->cache_dir), "%s", ctx->save_dir);
    }
    ensure_dir_recursive(ctx->save_dir);
    ensure_dir_recursive(ctx->cache_dir);

    pthread_mutex_lock(&g_cs2_log_mutex);
    g_cs2_log_owner = ctx;
    cs2_log_to(cs2_log_bridge, ctx);
    pthread_mutex_unlock(&g_cs2_log_mutex);

    *out_core_ctx = ctx;
    return GAL_OK;
}

static gal_result_t cs2_core_load_game(void *core_ctx, const gal_game_launch_params_t *params) {
    GalCS2Context *ctx = (GalCS2Context *)core_ctx;
    if (!ctx || !params || !params->game_root_path || !params->game_root_path[0]) {
        return GAL_ERR_INVALID_ARG;
    }
    ctx->params = *params;
    snprintf(ctx->game_root, sizeof(ctx->game_root), "%s", params->game_root_path);
    trim_trailing_slash(ctx->game_root);

    if (strcmp(ctx->game_root, "__selftest__") == 0) {
        return run_catsystem2_selftest(ctx);
    }

    if (!path_is_dir(ctx->game_root)) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "CatSystem2 directory missing: %s", ctx->game_root);
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    ctx->files = cs2_files_open(ctx->game_root);
    if (!ctx->files) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "cs2_files_open failed: %s", cs2_error());
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    cs2_bytes doc = {NULL, 0};
    if (cs2_files_read(ctx->files, "config.int/startup.xml", &doc) == 0 ||
        cs2_files_read(ctx->files, "startup.xml", &doc) == 0) {
        ctx->startup = cs2_startup_parse(doc.data, doc.size);
        cs2_bytes_free(&doc);
    }

    int width = ctx->startup ? cs2_startup_number(ctx->startup, "SCREEN/width", 0) : 0;
    int height = ctx->startup ? cs2_startup_number(ctx->startup, "SCREEN/height", 0) : 0;
    if (width <= 0 || width > 8192) width = 1024;
    if (height <= 0 || height > 8192) height = 576;

    ctx->pictures = cs2_pictures_new(ctx->files, 0);
    if (!ctx->pictures) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "cs2_pictures_new failed: %s", cs2_error());
        return GAL_ERR_RUNTIME_FAULT;
    }
    ctx->audio = cs2_audio_new(ctx->files, GAL_CS2_AUDIO_RATE);
    ctx->render = cs2_render_new(ctx->files, ctx->pictures, width, height);

    if (!alloc_canvas(ctx, (uint32_t)width, (uint32_t)height)) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "Failed to allocate CatSystem2 framebuffer");
        return GAL_ERR_NO_MEMORY;
    }

    const char *start_entry = ctx->startup ? cs2_startup_value(ctx->startup, "SCRIPT/start") : NULL;
    char kcs_path[512];
    if (start_entry && !ends_with_icase(start_entry, ".cst")) {
        if (strchr(start_entry, '/') != NULL) {
            snprintf(kcs_path, sizeof(kcs_path), "%s", start_entry);
        } else {
            snprintf(kcs_path, sizeof(kcs_path), "kcs.int/%s", start_entry);
        }
    } else {
        snprintf(kcs_path, sizeof(kcs_path), "kcs.int/main.kcs");
    }

    ctx->kcs = cs2_kcs_load(ctx->files, kcs_path);
    if (ctx->kcs) {
        ctx->system = cs2_system_new(ctx->files, ctx->pictures, width, height);
        if (!ctx->system) {
            snprintf(ctx->last_error, sizeof(ctx->last_error), "cs2_system_new failed: %s", cs2_error());
            return GAL_ERR_RUNTIME_FAULT;
        }
        cs2_system_set_audio(ctx->system, ctx->audio);
        cs2_system_set_save_folder(ctx->system, ctx->save_dir);
        uint32_t var_size = 0;
        void *vars = cs2_system_variables(ctx->system, &var_size);
        cs2_kcs_set_variables(ctx->kcs, vars, var_size);
        cs2_kcs_set_gcall(ctx->kcs, cs2_system_gcall, ctx->system);
        ctx->kcs_mode = true;
        cs2_host_log(ctx, GAL_LOG_INFO, "CatSystem2 KCS boot: %s (%dx%d)", kcs_path, width, height);
    } else {
        char scene_path[512];
        scene_path[0] = '\0';
        if (params->entry_file_path && params->entry_file_path[0] && ends_with_icase(params->entry_file_path, ".cst")) {
            snprintf(scene_path, sizeof(scene_path), "%s", params->entry_file_path);
        } else if (start_entry && ends_with_icase(start_entry, ".cst")) {
            if (strchr(start_entry, '/') != NULL) {
                snprintf(scene_path, sizeof(scene_path), "%s", start_entry);
            } else {
                snprintf(scene_path, sizeof(scene_path), "scene.int/%s", start_entry);
            }
        } else if (find_first_cst_script(ctx->files, ctx->game_root, scene_path, sizeof(scene_path)) != 0) {
            snprintf(ctx->last_error, sizeof(ctx->last_error), "CatSystem2 found neither main.kcs nor .cst script");
            return GAL_ERR_GAME_LOAD_FAILED;
        }

        ctx->text_fmt = cs2_text_from(ctx->startup);
        ctx->scene = cs2_scene_new(ctx->files, ctx->text_fmt);
        if (!ctx->scene) {
            snprintf(ctx->last_error, sizeof(ctx->last_error), "cs2_scene_new failed: %s", cs2_error());
            return GAL_ERR_RUNTIME_FAULT;
        }
        cs2_scene_set_audio(ctx->scene, ctx->audio);
        if (cs2_scene_play(ctx->scene, scene_path) != 0) {
            snprintf(ctx->last_error, sizeof(ctx->last_error), "cs2_scene_play(%s) failed: %s", scene_path, cs2_error());
            return GAL_ERR_GAME_LOAD_FAILED;
        }
        cs2_scene_advance(ctx->scene);
        ctx->kcs_mode = false;
        cs2_host_log(ctx, GAL_LOG_INFO, "CatSystem2 scene fallback boot: %s (%dx%d)", scene_path, width, height);
    }

    render_current_canvas(ctx);
    ctx->loaded = true;
    return GAL_OK;
}

static gal_result_t cs2_core_frame_step(void *core_ctx, double delta_seconds) {
    (void)delta_seconds;
    GalCS2Context *ctx = (GalCS2Context *)core_ctx;
    if (!ctx || !ctx->loaded) {
        return GAL_ERR_NOT_INITIALIZED;
    }
    if (ctx->selftest_mode) {
        pthread_mutex_lock(&ctx->frame_mutex);
        ctx->frame_dirty = true;
        pthread_mutex_unlock(&ctx->frame_mutex);
        return GAL_OK;
    }

    if (ctx->kcs_mode && ctx->kcs && ctx->system) {
        if (!cs2_system_finished(ctx->system)) {
            int r = cs2_kcs_frame(ctx->kcs, 2000000u);
            if (r < 0) {
                snprintf(ctx->last_error, sizeof(ctx->last_error), "cs2_kcs_frame error: %s", cs2_error());
                return GAL_ERR_RUNTIME_FAULT;
            }
            cs2_system_frame(ctx->system);
        }
    }
    render_current_canvas(ctx);
    return GAL_OK;
}

static gal_result_t cs2_core_send_input(void *core_ctx, const gal_input_event_t *event) {
    GalCS2Context *ctx = (GalCS2Context *)core_ctx;
    if (!ctx || !ctx->loaded || !event) {
        return GAL_ERR_INVALID_ARG;
    }
    if (ctx->selftest_mode) {
        return GAL_OK;
    }

    int px = (int)lroundf(event->x);
    int py = (int)lroundf(event->y);
    if (ctx->kcs_mode && ctx->system) {
        switch (event->type) {
        case GAL_INPUT_POINTER_MOVE:
            cs2_system_pointer(ctx->system, px, py);
            break;
        case GAL_INPUT_POINTER_DOWN:
            cs2_system_pointer(ctx->system, px, py);
            cs2_system_click(ctx->system, px, py, 1);
            break;
        case GAL_INPUT_ACTION:
            switch (event->action) {
            case GAL_ACTION_CONFIRM:
                cs2_system_advance(ctx->system);
                break;
            case GAL_ACTION_CANCEL_MENU:
                cs2_system_press(ctx->system, CS2_LAYOUT_CANCEL);
                break;
            case GAL_ACTION_DPAD_UP:
                cs2_system_press(ctx->system, CS2_LAYOUT_UP);
                break;
            case GAL_ACTION_DPAD_DOWN:
                cs2_system_press(ctx->system, CS2_LAYOUT_DOWN);
                break;
            case GAL_ACTION_DPAD_LEFT:
                cs2_system_press(ctx->system, CS2_LAYOUT_LEFT);
                break;
            case GAL_ACTION_DPAD_RIGHT:
                cs2_system_press(ctx->system, CS2_LAYOUT_RIGHT);
                break;
            default:
                break;
            }
            break;
        default:
            break;
        }
    } else if (ctx->scene) {
        if (event->type == GAL_INPUT_POINTER_DOWN ||
            (event->type == GAL_INPUT_ACTION && event->action == GAL_ACTION_CONFIRM)) {
            cs2_scene_advance(ctx->scene);
            render_current_canvas(ctx);
        }
    }
    return GAL_OK;
}

static gal_result_t cs2_core_get_video_surface(void *core_ctx, gal_video_surface_t *out_surface) {
    GalCS2Context *ctx = (GalCS2Context *)core_ctx;
    if (!ctx || !out_surface) {
        return GAL_ERR_INVALID_ARG;
    }
    pthread_mutex_lock(&ctx->frame_mutex);
    out_surface->backend = GAL_SURFACE_BACKEND_SOFTWARE_BUFFER;
    out_surface->pixel_format = GAL_PIXEL_FORMAT_BGRA8888;
    out_surface->width = ctx->width;
    out_surface->height = ctx->height;
    out_surface->stride_bytes = ctx->width * 4u;
    out_surface->pixel_buffer = ctx->canvas;
    out_surface->metal_texture_handle = NULL;
    out_surface->frame_dirty = ctx->frame_dirty;
    ctx->frame_dirty = false;
    pthread_mutex_unlock(&ctx->frame_mutex);
    return GAL_OK;
}

static uint32_t cs2_core_audio_callback(void *core_ctx, float *out_interleaved_pcm, uint32_t frame_count, uint32_t sample_rate, uint32_t channels) {
    GalCS2Context *ctx = (GalCS2Context *)core_ctx;
    if (!ctx || !out_interleaved_pcm || frame_count == 0) {
        return 0;
    }
    if (channels == 0) channels = 2;
    if (sample_rate == 0) sample_rate = GAL_CS2_AUDIO_RATE;

    if (!ctx->audio) {
        memset(out_interleaved_pcm, 0, (size_t)frame_count * channels * sizeof(float));
        return frame_count;
    }

    int mix_rate = cs2_audio_rate(ctx->audio);
    if (mix_rate <= 0) mix_rate = GAL_CS2_AUDIO_RATE;

    uint32_t src_frames = (uint32_t)(((uint64_t)frame_count * (uint32_t)mix_rate + sample_rate - 1u) / sample_rate) + 1u;
    if (src_frames > 8192u) src_frames = 8192u;
    int16_t s16_buf[8192 * 2];
    cs2_audio_mix(ctx->audio, s16_buf, (int)src_frames);

    const double step = (double)mix_rate / (double)sample_rate;
    for (uint32_t i = 0; i < frame_count; ++i) {
        double pos = (double)i * step;
        uint32_t idx0 = (uint32_t)pos;
        if (idx0 >= src_frames) idx0 = src_frames - 1u;
        uint32_t idx1 = (idx0 + 1u < src_frames) ? (idx0 + 1u) : idx0;
        float frac = (float)(pos - (double)idx0);

        float l0 = (float)s16_buf[idx0 * 2 + 0] / 32768.0f;
        float r0 = (float)s16_buf[idx0 * 2 + 1] / 32768.0f;
        float l1 = (float)s16_buf[idx1 * 2 + 0] / 32768.0f;
        float r1 = (float)s16_buf[idx1 * 2 + 1] / 32768.0f;
        float l = l0 + (l1 - l0) * frac;
        float r = r0 + (r1 - r0) * frac;

        if (channels == 1) {
            out_interleaved_pcm[i] = 0.5f * (l + r);
        } else {
            out_interleaved_pcm[i * channels + 0] = l;
            out_interleaved_pcm[i * channels + 1] = r;
            for (uint32_t c = 2; c < channels; ++c) {
                out_interleaved_pcm[i * channels + c] = 0.0f;
            }
        }
    }
    return frame_count;
}

static gal_result_t cs2_core_save_state(void *core_ctx, uint32_t slot, const char *state_path) {
    GalCS2Context *ctx = (GalCS2Context *)core_ctx;
    if (!ctx || !ctx->loaded || !state_path || !state_path[0]) {
        return GAL_ERR_INVALID_ARG;
    }
    FILE *fp = fopen(state_path, "wb");
    if (!fp) {
        return GAL_ERR_IO;
    }
    size_t cursor = ctx->scene ? cs2_scene_cursor(ctx->scene) : 0;
    const char *scene_path = ctx->scene ? cs2_scene_path(ctx->scene) : "";
    fprintf(fp, "CS2_STATE=1\nSAVE_DIR=%s\nSCENE=%s\nCURSOR=%zu\n",
            ctx->save_dir, scene_path ? scene_path : "", cursor);
    fclose(fp);
    if (ctx->config.save_notify_cb) {
        ctx->config.save_notify_cb(slot, state_path, ctx->config.host_userdata);
    }
    return GAL_OK;
}

static gal_result_t cs2_core_load_state(void *core_ctx, uint32_t slot, const char *state_path) {
    (void)slot;
    GalCS2Context *ctx = (GalCS2Context *)core_ctx;
    if (!ctx || !ctx->loaded || !state_path || !state_path[0]) {
        return GAL_ERR_INVALID_ARG;
    }
    FILE *fp = fopen(state_path, "rb");
    if (!fp) {
        return GAL_ERR_IO;
    }
    char line[512];
    char scene_buf[256] = {0};
    size_t cursor = 0;
    while (fgets(line, sizeof(line), fp) != NULL) {
        size_t len = strlen(line);
        while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) {
            line[--len] = '\0';
        }
        if (strncmp(line, "SCENE=", 6) == 0) {
            snprintf(scene_buf, sizeof(scene_buf), "%s", line + 6);
        } else if (strncmp(line, "CURSOR=", 7) == 0) {
            cursor = (size_t)strtoull(line + 7, NULL, 10);
        }
    }
    fclose(fp);
    if (ctx->scene && scene_buf[0]) {
        if (cs2_scene_play(ctx->scene, scene_buf) == 0) {
            cs2_scene_seek(ctx->scene, cursor);
            render_current_canvas(ctx);
        }
    }
    return GAL_OK;
}

static void cs2_core_notify_memory_pressure(void *core_ctx, gal_memory_pressure_t level) {
    GalCS2Context *ctx = (GalCS2Context *)core_ctx;
    if (ctx && level == GAL_MEM_PRESSURE_CRITICAL) {
        cs2_host_log(ctx, GAL_LOG_WARN, "CatSystem2 received critical memory pressure notification");
    }
}

static void cs2_core_notify_jit_state_changed(void *core_ctx, bool jit_available, bool jit_enabled, uint32_t cache_limit_mb) {
    (void)core_ctx;
    (void)jit_available;
    (void)jit_enabled;
    (void)cache_limit_mb;
}

static void cs2_core_set_text_hook_enabled(void *core_ctx, bool enabled) {
    GalCS2Context *ctx = (GalCS2Context *)core_ctx;
    if (ctx) {
        ctx->text_hook_enabled = enabled;
    }
}

static void cs2_core_set_encoding_override(void *core_ctx, const char *encoding_name) {
    (void)core_ctx;
    (void)encoding_name;
}

static const char *cs2_core_get_last_error(void *core_ctx) {
    GalCS2Context *ctx = (GalCS2Context *)core_ctx;
    return (ctx && ctx->last_error[0]) ? ctx->last_error : NULL;
}

static void cs2_core_teardown(void *core_ctx) {
    GalCS2Context *ctx = (GalCS2Context *)core_ctx;
    if (!ctx) return;

    pthread_mutex_lock(&g_cs2_log_mutex);
    if (g_cs2_log_owner == ctx) {
        cs2_log_to(NULL, NULL);
        g_cs2_log_owner = NULL;
    }
    pthread_mutex_unlock(&g_cs2_log_mutex);

    if (ctx->kcs) { cs2_kcs_free(ctx->kcs); ctx->kcs = NULL; }
    if (ctx->system) { cs2_system_free(ctx->system); ctx->system = NULL; }
    if (ctx->render) { cs2_render_free(ctx->render); ctx->render = NULL; }
    if (ctx->scene) { cs2_scene_free(ctx->scene); ctx->scene = NULL; }
    if (ctx->text_fmt) { cs2_text_free(ctx->text_fmt); ctx->text_fmt = NULL; }
    if (ctx->audio) { cs2_audio_free(ctx->audio); ctx->audio = NULL; }
    if (ctx->pictures) { cs2_pictures_free(ctx->pictures); ctx->pictures = NULL; }
    if (ctx->startup) { cs2_startup_free(ctx->startup); ctx->startup = NULL; }
    if (ctx->files) { cs2_files_close(ctx->files); ctx->files = NULL; }

    pthread_mutex_lock(&ctx->frame_mutex);
    free(ctx->canvas);
    ctx->canvas = NULL;
    ctx->canvas_pixels = 0;
    pthread_mutex_unlock(&ctx->frame_mutex);
    pthread_mutex_destroy(&ctx->frame_mutex);
    free(ctx);
}

static const gal_core_vtable_t g_cs2_vtable = {
    .abi_version = GAL_CORE_ABI_VERSION,
    .descriptor = {
        .core_id = "galnexus.catsystem2",
        .display_name = "CatSystem2 (KCS + FES + HG3)",
        .version = "1.0.0",
        .license_spdx = "GPL-3.0-or-later",
        .engine_id = GAL_ENGINE_CATSYSTEM2,
        .supported_jit_backend = GAL_JIT_BACKEND_NONE,
        .supports_savestates = true,
        .supports_text_hook = true
    },
    .init = cs2_core_init,
    .load_game = cs2_core_load_game,
    .frame_step = cs2_core_frame_step,
    .send_input = cs2_core_send_input,
    .get_video_surface = cs2_core_get_video_surface,
    .audio_callback = cs2_core_audio_callback,
    .save_state = cs2_core_save_state,
    .load_state = cs2_core_load_state,
    .notify_memory_pressure = cs2_core_notify_memory_pressure,
    .notify_jit_state_changed = cs2_core_notify_jit_state_changed,
    .set_text_hook_enabled = cs2_core_set_text_hook_enabled,
    .set_encoding_override = cs2_core_set_encoding_override,
    .get_last_error = cs2_core_get_last_error,
    .teardown = cs2_core_teardown
};

GAL_API gal_result_t gal_core_catsystem2_register(void) {
    return gal_core_register_vtable(&g_cs2_vtable);
}
