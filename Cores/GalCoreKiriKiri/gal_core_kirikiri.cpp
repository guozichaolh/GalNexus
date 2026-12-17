#include "gal_core_abi.h"
#include "gal_krkr_plugins.h"
#include "gal_native_cores.h"
#include "gal_sdl_host.h"

#include "tjsCommHead.h"
#include "Application.h"
#include "CharacterSet.h"
#include "DebugIntf.h"
#include "EventIntf.h"
#include "SDLApplication.h"
#include "SysInitImpl.h"
#include "SysInitIntf.h"
#include "XP3Archive.h"

#include <SDL2/SDL.h>

#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <pthread.h>
#include <setjmp.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

extern void TVPAddSystemFontToFreeType(const std::string &storage, std::vector<tjs_string> *faces);
extern void TVPSetDefaultFontName(const tjs_char *name);
extern void gal_krkr_clear_loaded_plugins(void);
extern "C" void gal_krkr_reset_sysinit_state(void);
extern "C" void gal_krkr_get_window_size(int *out_w, int *out_h);

namespace {

struct GalKrkrContext {
    gal_core_init_config_t config{};
    gal_game_launch_params_t params{};
    std::string rootDir;
    std::string saveDir;
    std::string cacheDir;
    std::string fontDir;
    std::string customFontPath;
    std::string encodingOverride;
    std::string lastError;

    pthread_t thread{};
    bool threadStarted = false;
    volatile bool exitRequested = false;
    volatile bool finished = false;
    int exitCode = 0;
    bool textHookEnabled = true;
    std::mutex mutex;
};

static std::mutex g_krkr_active_mutex;
static GalKrkrContext *g_active_krkr_ctx = nullptr;
static thread_local sigjmp_buf t_krkr_exit_jmp;
static thread_local bool t_krkr_exit_jmp_armed = false;

static void krkr_log_msg(GalKrkrContext *ctx, gal_log_level_t lvl, const std::string &msg) {
    if (ctx && ctx->config.log_cb) {
        ctx->config.log_cb(lvl, "galnexus.krkrsdl2", msg.c_str(), ctx->config.host_userdata);
    }
}

static bool file_exists(const std::string &path) {
    struct stat st;
    return !path.empty() && stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

static std::string ensure_trailing_slash(const std::string &p) {
    if (p.empty() || p.back() == '/') return p;
    return p + "/";
}

static std::string join_path(const std::string &dir, const std::string &leaf) {
    if (dir.empty()) return leaf;
    return ensure_trailing_slash(dir) + leaf;
}

static void on_tvp_log_line(const ttstr &line) {
    std::lock_guard<std::mutex> gLk(g_krkr_active_mutex);
    GalKrkrContext *ctx = g_active_krkr_ctx;
    if (!ctx) return;

    std::string utf8;
    TVPUtf16ToUtf8(utf8, line.AsStdString());
    if (utf8.empty()) return;

    bool isDiag = (utf8.find("(info)") != std::string::npos ||
                   utf8.find("OS :") == 0 ||
                   utf8.find("CPU") == 0 ||
                   utf8.find("Program") == 0);

    if (ctx->config.log_cb) {
        ctx->config.log_cb(GAL_LOG_INFO, "galnexus.krkrsdl2", utf8.c_str(), ctx->config.host_userdata);
    }
    if (!isDiag && ctx->textHookEnabled && ctx->config.text_hook_cb) {
        ctx->config.text_hook_cb("", utf8.c_str(), ctx->config.host_userdata);
    }
}

static void preload_krkr_fonts(const GalKrkrContext *ctx) {
    std::vector<std::string> candidates;
    if (!ctx->customFontPath.empty() && file_exists(ctx->customFontPath)) {
        candidates.push_back(ctx->customFontPath);
    }
    if (!ctx->rootDir.empty()) {
        const char *localFonts[] = {
            "default.ttf", "default.otf", "default.ttc",
            "font.ttf", "font.otf", "font.ttc"
        };
        for (size_t i = 0; i < sizeof(localFonts) / sizeof(localFonts[0]); ++i) {
            std::string p = join_path(ctx->rootDir, localFonts[i]);
            if (file_exists(p)) candidates.push_back(p);
        }
    }
    if (!ctx->fontDir.empty()) {
        const char *bundledFonts[] = {
            "default.ttf", "NotoSansCJK.ttc", "SourceHanSans.ttc"
        };
        for (size_t i = 0; i < sizeof(bundledFonts) / sizeof(bundledFonts[0]); ++i) {
            std::string p = join_path(ctx->fontDir, bundledFonts[i]);
            if (file_exists(p)) candidates.push_back(p);
        }
    }
    const char *iosSystemFonts[] = {
        "/System/Library/Fonts/LanguageSupport/PingFang.ttc",
        "/System/Library/Fonts/Core/HiraginoSansGB.ttc",
        "/System/Library/Fonts/CoreAddition/HeitiSC.ttc",
        "/System/Library/Fonts/Core/STHeiti-Light.ttc",
        "/System/Library/Fonts/Core/Helvetica.ttc"
    };
    for (size_t i = 0; i < sizeof(iosSystemFonts) / sizeof(iosSystemFonts[0]); ++i) {
        if (file_exists(iosSystemFonts[i])) {
            candidates.push_back(iosSystemFonts[i]);
        }
    }

    tjs_string defaultFace;
    for (size_t i = 0; i < candidates.size(); ++i) {
        std::vector<tjs_string> faces;
        try {
            TVPAddSystemFontToFreeType(candidates[i], &faces);
        } catch (...) {
            continue;
        }
        if (defaultFace.empty() && !faces.empty()) {
            defaultFace = faces[0];
        }
    }
    if (!defaultFace.empty()) {
        TVPSetDefaultFontName(defaultFace.c_str());
    }
}

static std::string select_project_launch_target(const std::string &rootDir) {
    if (file_exists(join_path(rootDir, "startup.tjs"))) {
        return rootDir;
    }
    std::string dataSubStartup = join_path(join_path(rootDir, "data"), "startup.tjs");
    if (file_exists(dataSubStartup)) {
        return join_path(rootDir, "data");
    }
    std::string dataXp3 = join_path(rootDir, "data.xp3");
    if (file_exists(dataXp3)) {
        return dataXp3;
    }
    return rootDir;
}

static void *krkr_thread_main(void *arg) {
    auto *ctx = static_cast<GalKrkrContext *>(arg);
    t_krkr_exit_jmp_armed = true;

    int jumpStatus = sigsetjmp(t_krkr_exit_jmp, 1);
    if (jumpStatus != 0) {
        ctx->exitCode = (jumpStatus == 999) ? 0 : jumpStatus;
        t_krkr_exit_jmp_armed = false;
        ctx->finished = true;
        return nullptr;
    }

    SDL_SetHint(SDL_HINT_VIDEODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_AUDIODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_RENDER_DRIVER, "software");

    chdir(ctx->rootDir.c_str());

    gal_krkr_set_runtime_paths(
        ctx->rootDir,
        ctx->saveDir,
        ctx->cacheDir,
        ctx->config.log_cb,
        ctx->config.host_userdata
    );

    gal_krkr_reset_sysinit_state();
    preload_krkr_fonts(ctx);
    gal_krkr_configure_xp3_filter(
        ctx->rootDir,
        ctx->saveDir,
        ctx->config.jit_available && ctx->config.jit_enabled,
        ctx->config.jit_code_cache_limit_mb > 0 ? ctx->config.jit_code_cache_limit_mb : 32u
    );
    gal_krkr_register_wave_decoders();
    TVPSetOnLog(on_tvp_log_line);

    std::string dataPathArg = "-datapath=" + ctx->saveDir;
    std::string targetArg = select_project_launch_target(ctx->rootDir);
    std::vector<std::string> argStrings;
    argStrings.push_back(ctx->rootDir);
    argStrings.push_back("-userconf=no");
    argStrings.push_back(dataPathArg);
    argStrings.push_back(targetArg);

    std::vector<char *> argvPtrs(argStrings.size(), nullptr);
    for (size_t i = 0; i < argStrings.size(); ++i) {
        argvPtrs[i] = const_cast<char *>(argStrings[i].c_str());
    }

    try {
        krkrsdl2_pre_init_platform();
        krkrsdl2_convert_set_args(static_cast<int>(argvPtrs.size()), argvPtrs.data());

        bool earlyTerm = krkrsdl2_init_platform();
        if (!earlyTerm && !ctx->exitRequested) {
            krkr_log_msg(ctx, GAL_LOG_INFO, "krkrsdl2 started cleanly for " + targetArg);
            krkrsdl2_run_main_loop();
        } else if (earlyTerm) {
            ctx->lastError = "KiriKiri 启动脚本初始化失败（若为加密 XP3 封包请在游戏设置挂载 xp3filter.wasm 或解密密钥）";
        }
        krkrsdl2_cleanup();
    } catch (const std::exception &e) {
        ctx->lastError = std::string("KiriKiri 运行异常: ") + e.what();
        krkr_log_msg(ctx, GAL_LOG_ERROR, ctx->lastError);
    } catch (...) {
        ctx->lastError = "KiriKiri 脚本执行异常（请检查 data.xp3 / XP3 解密插件 / 文本编码）";
        krkr_log_msg(ctx, GAL_LOG_ERROR, ctx->lastError);
    }

    TVPSetOnLog(nullptr);
    gal_krkr_plugins_reset_all();
    gal_krkr_clear_loaded_plugins();
    gal_krkr_reset_sysinit_state();

    t_krkr_exit_jmp_armed = false;
    ctx->finished = true;
    return nullptr;
}

static SDL_Keycode map_action_to_key(gal_action_t act, bool *outIsMouse, Uint8 *outMouseBtn) {
    *outIsMouse = false;
    *outMouseBtn = 0;
    switch (act) {
        case GAL_ACTION_CONFIRM: return SDLK_RETURN;
        case GAL_ACTION_CANCEL_MENU:
            *outIsMouse = true;
            *outMouseBtn = SDL_BUTTON_RIGHT;
            return SDLK_ESCAPE;
        case GAL_ACTION_BACKLOG: return SDLK_PAGEUP;
        case GAL_ACTION_SKIP_HOLD_START:
        case GAL_ACTION_SKIP_HOLD_END: return SDLK_LCTRL;
        case GAL_ACTION_AUTO_TOGGLE: return SDLK_a;
        case GAL_ACTION_HIDE_UI_TOGGLE: return SDLK_SPACE;
        case GAL_ACTION_FORCE_SKIP_VIDEO: return SDLK_ESCAPE;
        case GAL_ACTION_QUICK_SAVE: return SDLK_F5;
        case GAL_ACTION_QUICK_LOAD: return SDLK_F9;
        case GAL_ACTION_DPAD_UP: return SDLK_UP;
        case GAL_ACTION_DPAD_DOWN: return SDLK_DOWN;
        case GAL_ACTION_DPAD_LEFT: return SDLK_LEFT;
        case GAL_ACTION_DPAD_RIGHT: return SDLK_RIGHT;
        default: return SDLK_UNKNOWN;
    }
}

static gal_result_t krkr_abi_init(const gal_core_init_config_t *config, void **out_ctx) {
    if (!config || !out_ctx) return GAL_ERR_INVALID_ARG;
    auto *ctx = new GalKrkrContext();
    ctx->config = *config;
    if (config->save_dir_path) ctx->saveDir = config->save_dir_path;
    if (config->cache_dir_path) ctx->cacheDir = config->cache_dir_path;
    if (config->font_dir_path) ctx->fontDir = config->font_dir_path;
    if (config->default_encoding) ctx->encodingOverride = config->default_encoding;
    *out_ctx = ctx;
    return GAL_OK;
}

static gal_result_t krkr_abi_load_game(void *core_ctx, const gal_game_launch_params_t *params) {
    if (!core_ctx || !params || !params->game_root_path) return GAL_ERR_INVALID_ARG;
    auto *ctx = static_cast<GalKrkrContext *>(core_ctx);

    {
        std::lock_guard<std::mutex> gLk(g_krkr_active_mutex);
        if (g_active_krkr_ctx != nullptr && g_active_krkr_ctx != ctx) {
            ctx->lastError = "同一时刻仅允许运行一个 KiriKiri 核心实例";
            return GAL_ERR_ALREADY_INITIALIZED;
        }
        g_active_krkr_ctx = ctx;
    }

    ctx->params = *params;
    ctx->rootDir = params->game_root_path;
    if (params->encoding_override && params->encoding_override[0] != '\0') {
        ctx->encodingOverride = params->encoding_override;
    }
    if (params->custom_font_path) {
        ctx->customFontPath = params->custom_font_path;
    }
    ctx->lastError.clear();
    ctx->exitRequested = false;
    ctx->finished = false;
    ctx->exitCode = 0;
    gal_sdl_host_reset();

    if (pthread_create(&ctx->thread, nullptr, krkr_thread_main, ctx) != 0) {
        std::lock_guard<std::mutex> gLk(g_krkr_active_mutex);
        if (g_active_krkr_ctx == ctx) g_active_krkr_ctx = nullptr;
        ctx->lastError = "创建 KiriKiri 线程失败";
        return GAL_ERR_RUNTIME_FAULT;
    }
    ctx->threadStarted = true;
    return GAL_OK;
}

static gal_result_t krkr_abi_frame_step(void *core_ctx, double) {
    if (!core_ctx) return GAL_ERR_INVALID_ARG;
    auto *ctx = static_cast<GalKrkrContext *>(core_ctx);
    if (ctx->finished) {
        return ctx->lastError.empty() ? GAL_ERR_CANCELLED : GAL_ERR_RUNTIME_FAULT;
    }
    return GAL_OK;
}

static gal_result_t krkr_abi_send_input(void *core_ctx, const gal_input_event_t *event) {
    if (!core_ctx || !event) return GAL_ERR_INVALID_ARG;

    int gameW = 1280;
    int gameH = 720;
    gal_krkr_get_window_size(&gameW, &gameH);
    if (gameW <= 0) gameW = 1280;
    if (gameH <= 0) gameH = 720;

    int px = static_cast<int>(event->x * static_cast<float>(gameW));
    int py = static_cast<int>(event->y * static_cast<float>(gameH));
    if (px < 0) px = 0;
    if (px >= gameW) px = gameW - 1;
    if (py < 0) py = 0;
    if (py >= gameH) py = gameH - 1;

    SDL_Event sdlEv{};
    switch (event->type) {
        case GAL_INPUT_POINTER_DOWN:
            sdlEv.type = SDL_MOUSEMOTION;
            sdlEv.motion.x = px;
            sdlEv.motion.y = py;
            SDL_PushEvent(&sdlEv);
            memset(&sdlEv, 0, sizeof(sdlEv));
            sdlEv.type = SDL_MOUSEBUTTONDOWN;
            sdlEv.button.button = (event->pointer_id == 2) ? SDL_BUTTON_RIGHT : SDL_BUTTON_LEFT;
            sdlEv.button.state = SDL_PRESSED;
            sdlEv.button.clicks = 1;
            sdlEv.button.x = px;
            sdlEv.button.y = py;
            SDL_PushEvent(&sdlEv);
            return GAL_OK;

        case GAL_INPUT_POINTER_MOVE:
            sdlEv.type = SDL_MOUSEMOTION;
            sdlEv.motion.x = px;
            sdlEv.motion.y = py;
            SDL_PushEvent(&sdlEv);
            return GAL_OK;

        case GAL_INPUT_POINTER_UP:
            sdlEv.type = SDL_MOUSEBUTTONUP;
            sdlEv.button.button = (event->pointer_id == 2) ? SDL_BUTTON_RIGHT : SDL_BUTTON_LEFT;
            sdlEv.button.state = SDL_RELEASED;
            sdlEv.button.clicks = 1;
            sdlEv.button.x = px;
            sdlEv.button.y = py;
            SDL_PushEvent(&sdlEv);
            return GAL_OK;

        case GAL_INPUT_ACTION: {
            if (event->action == GAL_ACTION_FORCE_SKIP_VIDEO) {
                gal_krkr_video_stop_all();
            }
            bool isMouse = false;
            Uint8 btn = 0;
            SDL_Keycode key = map_action_to_key(event->action, &isMouse, &btn);
            if (isMouse) {
                sdlEv.type = SDL_MOUSEBUTTONDOWN;
                sdlEv.button.button = btn;
                sdlEv.button.state = SDL_PRESSED;
                sdlEv.button.clicks = 1;
                sdlEv.button.x = gameW / 2;
                sdlEv.button.y = gameH / 2;
                SDL_PushEvent(&sdlEv);
                sdlEv.type = SDL_MOUSEBUTTONUP;
                sdlEv.button.state = SDL_RELEASED;
                SDL_PushEvent(&sdlEv);
                return GAL_OK;
            }
            if (key == SDLK_UNKNOWN) return GAL_OK;

            if (event->action == GAL_ACTION_SKIP_HOLD_START) {
                sdlEv.type = SDL_KEYDOWN;
                sdlEv.key.state = SDL_PRESSED;
                sdlEv.key.keysym.sym = key;
                sdlEv.key.keysym.scancode = SDL_GetScancodeFromKey(key);
                SDL_PushEvent(&sdlEv);
                return GAL_OK;
            }
            if (event->action == GAL_ACTION_SKIP_HOLD_END) {
                sdlEv.type = SDL_KEYUP;
                sdlEv.key.state = SDL_RELEASED;
                sdlEv.key.keysym.sym = key;
                sdlEv.key.keysym.scancode = SDL_GetScancodeFromKey(key);
                SDL_PushEvent(&sdlEv);
                return GAL_OK;
            }

            sdlEv.type = SDL_KEYDOWN;
            sdlEv.key.state = SDL_PRESSED;
            sdlEv.key.keysym.sym = key;
            sdlEv.key.keysym.scancode = SDL_GetScancodeFromKey(key);
            SDL_PushEvent(&sdlEv);
            sdlEv.type = SDL_KEYUP;
            sdlEv.key.state = SDL_RELEASED;
            SDL_PushEvent(&sdlEv);
            return GAL_OK;
        }

        case GAL_INPUT_KEY_DOWN:
        case GAL_INPUT_KEY_UP:
            sdlEv.type = (event->type == GAL_INPUT_KEY_DOWN) ? SDL_KEYDOWN : SDL_KEYUP;
            sdlEv.key.state = (event->type == GAL_INPUT_KEY_DOWN) ? SDL_PRESSED : SDL_RELEASED;
            sdlEv.key.keysym.sym = static_cast<SDL_Keycode>(event->key_code);
            sdlEv.key.keysym.scancode = SDL_GetScancodeFromKey(sdlEv.key.keysym.sym);
            SDL_PushEvent(&sdlEv);
            return GAL_OK;

        default:
            return GAL_ERR_INVALID_ARG;
    }
}

static gal_result_t krkr_abi_get_video_surface(void *, gal_video_surface_t *out_surface) {
    if (!out_surface) return GAL_ERR_INVALID_ARG;
    gal_sdl_host_get_latest_frame(out_surface);
    return GAL_OK;
}

static uint32_t krkr_abi_audio_callback(void *, float *out_pcm, uint32_t frames, uint32_t rate, uint32_t channels) {
    return gal_sdl_host_pull_audio(out_pcm, frames, rate, channels);
}

static void krkr_abi_notify_memory_pressure(void *core_ctx, gal_memory_pressure_t level) {
    if (!core_ctx || level == GAL_MEM_PRESSURE_NORMAL) return;
    tjs_int tvpLevel = (level == GAL_MEM_PRESSURE_CRITICAL) ? TVP_COMPACT_LEVEL_MAX : TVP_COMPACT_LEVEL_MINIMIZE;
    TVPDeliverCompactEvent(tvpLevel);
    TVPClearXP3SegmentCache();
}

static void krkr_abi_notify_jit_changed(void *core_ctx, bool avail, bool enabled, uint32_t limit_mb) {
    if (!core_ctx) return;
    auto *ctx = static_cast<GalKrkrContext *>(core_ctx);
    ctx->config.jit_available = avail;
    ctx->config.jit_enabled = enabled;
    ctx->config.jit_code_cache_limit_mb = limit_mb;
    gal_krkr_update_xp3_jit(avail && enabled, limit_mb);
}

static void krkr_abi_set_text_hook(void *core_ctx, bool enabled) {
    if (!core_ctx) return;
    auto *ctx = static_cast<GalKrkrContext *>(core_ctx);
    ctx->textHookEnabled = enabled;
}

static const char *krkr_abi_get_last_error(void *core_ctx) {
    if (!core_ctx) return nullptr;
    auto *ctx = static_cast<GalKrkrContext *>(core_ctx);
    return ctx->lastError.empty() ? nullptr : ctx->lastError.c_str();
}

static void krkr_abi_teardown(void *core_ctx) {
    if (!core_ctx) return;
    auto *ctx = static_cast<GalKrkrContext *>(core_ctx);
    ctx->exitRequested = true;
    gal_krkr_video_stop_all();

    if (ctx->threadStarted) {
        SDL_Event quitEv{};
        quitEv.type = SDL_QUIT;
        SDL_PushEvent(&quitEv);
        pthread_join(ctx->thread, nullptr);
        ctx->threadStarted = false;
    }

    TVPSetOnLog(nullptr);
    gal_krkr_plugins_reset_all();
    gal_sdl_host_reset();

    {
        std::lock_guard<std::mutex> gLk(g_krkr_active_mutex);
        if (g_active_krkr_ctx == ctx) {
            g_active_krkr_ctx = nullptr;
        }
    }
    delete ctx;
}

static const gal_core_vtable_t g_kirikiri_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.krkrsdl2",
        "KiriKiri2 / KiriKiriZ (krkrsdl2 + WAMR XP3 + FFmpeg)",
        "2.0.0-krkrsdl2",
        "MIT",
        GAL_ENGINE_KIRIKIRIZ,
        GAL_JIT_BACKEND_WAMR_FAST_JIT,
        true,
        true
    },
    krkr_abi_init,
    krkr_abi_load_game,
    krkr_abi_frame_step,
    krkr_abi_send_input,
    krkr_abi_get_video_surface,
    krkr_abi_audio_callback,
    nullptr,
    nullptr,
    krkr_abi_notify_memory_pressure,
    krkr_abi_notify_jit_changed,
    krkr_abi_set_text_hook,
    nullptr,
    krkr_abi_get_last_error,
    krkr_abi_teardown
};

} // namespace

extern "C" __attribute__((visibility("hidden"), noreturn)) void gal_krkr_exit_trap(int code) {
    if (t_krkr_exit_jmp_armed) {
        siglongjmp(t_krkr_exit_jmp, code == 0 ? 999 : code);
    }
    pthread_exit(nullptr);
}

GAL_API gal_result_t gal_core_kirikiri_register(void) {
    return gal_core_register_vtable(&g_kirikiri_vtable);
}
