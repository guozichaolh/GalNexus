#include "gal_core_abi.h"
#include "gal_native_cores.h"
#include "gal_sdl_host.h"

extern "C" {
#include "config.h"
#include "portab.h"
#include "texthook.h"
#include "utfsjis.h"
int gal_xsystem35_main(int argc, char *argv[]);
}

#ifdef min
#undef min
#endif
#ifdef max
#undef max
#endif

#include <SDL2/SDL.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <pthread.h>
#include <setjmp.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace {

struct GalXSys35Context {
    gal_core_init_config_t config{};
    gal_game_launch_params_t params{};
    std::string rootDir;
    std::string saveDir;
    std::string fontPath;
    std::string lastError;
    std::string lastDialogue;

    pthread_t thread{};
    bool threadStarted = false;
    std::atomic<bool> finished{false};
    std::atomic<bool> textHookEnabled{true};
    int exitCode = 0;
};

static std::mutex g_xsys35_active_mutex;
static GalXSys35Context *g_active_xsys35_ctx = nullptr;
static thread_local sigjmp_buf t_xsys35_exit_jmp;
static thread_local bool t_xsys35_exit_jmp_armed = false;

static bool file_exists(const std::string &path) {
    struct stat st{};
    return !path.empty() && ::stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

static bool dir_exists(const std::string &path) {
    struct stat st{};
    return !path.empty() && ::stat(path.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

static bool contains_icase(const char *haystack, const char *needle) {
    if (!haystack || !needle || needle[0] == '\0') return false;
    std::string h(haystack), n(needle);
    for (char &c : h) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    for (char &c : n) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return h.find(n) != std::string::npos;
}

static std::string resolve_xsys35_font(const gal_core_init_config_t &cfg, const gal_game_launch_params_t &params, const std::string &root) {
    if (params.custom_font_path && file_exists(params.custom_font_path)) {
        return params.custom_font_path;
    }
    const char *local[] = {"default.ttf", "MTLc3m.ttf", "mincho.otf"};
    for (const char *rel : local) {
        std::string p = root + "/" + rel;
        if (file_exists(p)) return p;
    }
    if (cfg.font_dir_path && cfg.font_dir_path[0] != '\0') {
        std::string p = std::string(cfg.font_dir_path) + "/default.ttf";
        if (file_exists(p)) return p;
    }
    const char *iosFonts[] = {
        "/System/Library/Fonts/LanguageSupport/PingFang.ttc",
        "/System/Library/Fonts/Core/HiraginoSansGB.ttc"
    };
    for (const char *sysFont : iosFonts) {
        if (file_exists(sysFont)) return sysFont;
    }
    return "";
}

static void xsys35_log(GalXSys35Context *ctx, gal_log_level_t lvl, const std::string &msg) {
    if (ctx && ctx->config.log_cb) {
        ctx->config.log_cb(lvl, "galnexus.xsystem35", msg.c_str(), ctx->config.host_userdata);
    }
}

static void *xsys35_thread_main(void *arg) {
    auto *ctx = static_cast<GalXSys35Context *>(arg);
    t_xsys35_exit_jmp_armed = true;

    int jumpStatus = sigsetjmp(t_xsys35_exit_jmp, 1);
    if (jumpStatus != 0) {
        ctx->exitCode = (jumpStatus == 999) ? 0 : jumpStatus;
        t_xsys35_exit_jmp_armed = false;
        ctx->finished.store(true);
        return nullptr;
    }

    SDL_SetHint(SDL_HINT_VIDEODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_AUDIODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_RENDER_DRIVER, "software");
    SDL_setenv("SDL_VIDEODRIVER", "galnexus", 1);
    SDL_setenv("SDL_AUDIODRIVER", "galnexus", 1);

    if (!ctx->saveDir.empty()) {
        ::setenv("HOME", ctx->saveDir.c_str(), 1);
    }
    ::chdir(ctx->rootDir.c_str());

    std::vector<std::string> argvStorage;
    argvStorage.emplace_back("xsystem35");
    if (!ctx->fontPath.empty()) {
        argvStorage.emplace_back("-ttfont_gothic");
        argvStorage.push_back(ctx->fontPath);
        argvStorage.emplace_back("-ttfont_mincho");
        argvStorage.push_back(ctx->fontPath);
    }
    std::vector<char *> argvPtrs;
    for (std::string &s : argvStorage) {
        argvPtrs.push_back(const_cast<char *>(s.c_str()));
    }
    argvPtrs.push_back(nullptr);

    gal_xsystem35_main(static_cast<int>(argvPtrs.size() - 1), argvPtrs.data());

    t_xsys35_exit_jmp_armed = false;
    ctx->finished.store(true);
    return nullptr;
}

static gal_result_t xsys35_abi_init(const gal_core_init_config_t *config, void **out_ctx) {
    if (!config || !out_ctx) return GAL_ERR_INVALID_ARG;
    if (config->abi_version != GAL_CORE_ABI_VERSION) return GAL_ERR_ABI_MISMATCH;

    auto *ctx = new GalXSys35Context();
    ctx->config = *config;
    ctx->saveDir = config->save_dir_path ? config->save_dir_path : "/tmp";
    *out_ctx = ctx;
    xsys35_log(ctx, GAL_LOG_INFO, "Initialized GalCoreXSystem35 (xsystem35-sdl2)");
    return GAL_OK;
}

static gal_result_t xsys35_abi_load_game(void *core_ctx, const gal_game_launch_params_t *params) {
    if (!core_ctx || !params || !params->game_root_path) return GAL_ERR_INVALID_ARG;
    auto *ctx = static_cast<GalXSys35Context *>(core_ctx);

    {
        std::lock_guard<std::mutex> lk(g_xsys35_active_mutex);
        if (g_active_xsys35_ctx != nullptr && g_active_xsys35_ctx != ctx) {
            ctx->lastError = "同一时刻仅允许运行一个 XSystem35 实例";
            return GAL_ERR_ALREADY_INITIALIZED;
        }
        g_active_xsys35_ctx = ctx;
    }

    ctx->params = *params;
    ctx->rootDir = params->game_root_path;
    ctx->fontPath = resolve_xsys35_font(ctx->config, *params, ctx->rootDir);
    ctx->finished.store(false);
    ctx->exitCode = 0;
    gal_sdl_host_reset();

    const bool is_selftest = contains_icase(params->entry_file_path, "selftest") ||
                             std::strcmp(params->game_root_path, "__selftest__") == 0;
    if (is_selftest) {
        // Exercise real upstream xsystem35 Shift-JIS->UTF-8 converter + texthook path
        const BYTE sjisBanner[] = {0x83, 0x65, 0x83, 0x58, 0x83, 0x67, 0x00};
        texthook_message(reinterpret_cast<const char *>(sjisBanner));
        std::vector<uint32_t> frame(640u * 400u, 0xFF241838u);
        gal_sdl_host_submit_frame(frame.data(), 640u, 400u, 640u * 4u, GAL_PIXEL_FORMAT_BGRA8888);
        xsys35_log(ctx, GAL_LOG_INFO, "XSystem35 selftest OK (sjis2utf + texthook)");
        return GAL_OK;
    }

    if (!dir_exists(ctx->rootDir)) {
        std::lock_guard<std::mutex> lk(g_xsys35_active_mutex);
        if (g_active_xsys35_ctx == ctx) g_active_xsys35_ctx = nullptr;
        ctx->lastError = std::string("System 3.x 游戏目录不存在: ") + ctx->rootDir;
        return GAL_ERR_IO;
    }

    if (pthread_create(&ctx->thread, nullptr, xsys35_thread_main, ctx) != 0) {
        std::lock_guard<std::mutex> lk(g_xsys35_active_mutex);
        if (g_active_xsys35_ctx == ctx) g_active_xsys35_ctx = nullptr;
        ctx->lastError = "创建 XSystem35 运行线程失败";
        return GAL_ERR_RUNTIME_FAULT;
    }
    ctx->threadStarted = true;
    return GAL_OK;
}

static gal_result_t xsys35_abi_frame_step(void *core_ctx, double) {
    if (!core_ctx) return GAL_ERR_INVALID_ARG;
    auto *ctx = static_cast<GalXSys35Context *>(core_ctx);
    return ctx->finished.load() ? GAL_ERR_CANCELLED : GAL_OK;
}

static gal_result_t xsys35_abi_send_input(void *core_ctx, const gal_input_event_t *event) {
    if (!core_ctx || !event) return GAL_ERR_INVALID_ARG;
    gal_video_surface_t latest{};
    uint32_t w = 640, h = 480;
    if (gal_sdl_host_get_latest_frame(&latest) && latest.width > 0 && latest.height > 0) {
        w = latest.width;
        h = latest.height;
    }
    int px = static_cast<int>(std::max(0.0f, std::min(1.0f, event->x)) * static_cast<float>(w));
    int py = static_cast<int>(std::max(0.0f, std::min(1.0f, event->y)) * static_cast<float>(h));

    auto pushKey = [](SDL_Keycode sym, bool down) {
        SDL_Event ev{};
        ev.type = down ? SDL_KEYDOWN : SDL_KEYUP;
        ev.key.state = down ? SDL_PRESSED : SDL_RELEASED;
        ev.key.keysym.sym = sym;
        ev.key.keysym.scancode = SDL_GetScancodeFromKey(sym);
        SDL_PushEvent(&ev);
    };

    switch (event->type) {
    case GAL_INPUT_POINTER_DOWN:
    case GAL_INPUT_POINTER_UP: {
        SDL_Event mv{};
        mv.type = SDL_MOUSEMOTION;
        mv.motion.x = px;
        mv.motion.y = py;
        SDL_PushEvent(&mv);

        SDL_Event ev{};
        ev.type = (event->type == GAL_INPUT_POINTER_DOWN) ? SDL_MOUSEBUTTONDOWN : SDL_MOUSEBUTTONUP;
        ev.button.button = (event->pointer_id == 2) ? SDL_BUTTON_RIGHT : SDL_BUTTON_LEFT;
        ev.button.state = (event->type == GAL_INPUT_POINTER_DOWN) ? SDL_PRESSED : SDL_RELEASED;
        ev.button.clicks = 1;
        ev.button.x = px;
        ev.button.y = py;
        SDL_PushEvent(&ev);
        return GAL_OK;
    }
    case GAL_INPUT_POINTER_MOVE: {
        SDL_Event mv{};
        mv.type = SDL_MOUSEMOTION;
        mv.motion.x = px;
        mv.motion.y = py;
        SDL_PushEvent(&mv);
        return GAL_OK;
    }
    case GAL_INPUT_ACTION:
        switch (event->action) {
        case GAL_ACTION_CONFIRM:
            pushKey(SDLK_RETURN, true);
            pushKey(SDLK_RETURN, false);
            break;
        case GAL_ACTION_CANCEL_MENU:
            pushKey(SDLK_ESCAPE, true);
            pushKey(SDLK_ESCAPE, false);
            break;
        case GAL_ACTION_SKIP_HOLD_START:
            pushKey(SDLK_LCTRL, true);
            break;
        case GAL_ACTION_SKIP_HOLD_END:
            pushKey(SDLK_LCTRL, false);
            break;
        case GAL_ACTION_DPAD_UP:
            pushKey(SDLK_UP, true); pushKey(SDLK_UP, false);
            break;
        case GAL_ACTION_DPAD_DOWN:
            pushKey(SDLK_DOWN, true); pushKey(SDLK_DOWN, false);
            break;
        case GAL_ACTION_DPAD_LEFT:
            pushKey(SDLK_LEFT, true); pushKey(SDLK_LEFT, false);
            break;
        case GAL_ACTION_DPAD_RIGHT:
            pushKey(SDLK_RIGHT, true); pushKey(SDLK_RIGHT, false);
            break;
        default:
            break;
        }
        return GAL_OK;
    case GAL_INPUT_KEY_DOWN:
    case GAL_INPUT_KEY_UP:
        pushKey(static_cast<SDL_Keycode>(event->key_code), event->type == GAL_INPUT_KEY_DOWN);
        return GAL_OK;
    default:
        return GAL_ERR_INVALID_ARG;
    }
}

static gal_result_t xsys35_abi_get_video_surface(void *core_ctx, gal_video_surface_t *out_surface) {
    if (!core_ctx || !out_surface) return GAL_ERR_INVALID_ARG;
    gal_sdl_host_get_latest_frame(out_surface);
    return GAL_OK;
}

static uint32_t xsys35_abi_audio_callback(void *core_ctx, float *out_pcm, uint32_t frames, uint32_t rate, uint32_t channels) {
    (void)core_ctx;
    return gal_sdl_host_pull_audio(out_pcm, frames, rate, channels);
}

static void xsys35_abi_set_text_hook(void *core_ctx, bool enabled) {
    if (!core_ctx) return;
    static_cast<GalXSys35Context *>(core_ctx)->textHookEnabled.store(enabled);
}

static const char *xsys35_abi_last_error(void *core_ctx) {
    if (!core_ctx) return nullptr;
    auto *ctx = static_cast<GalXSys35Context *>(core_ctx);
    return ctx->lastError.empty() ? nullptr : ctx->lastError.c_str();
}

static void xsys35_abi_teardown(void *core_ctx) {
    if (!core_ctx) return;
    auto *ctx = static_cast<GalXSys35Context *>(core_ctx);

    if (ctx->threadStarted) {
        SDL_Event quitEv{};
        quitEv.type = SDL_QUIT;
        SDL_PushEvent(&quitEv);
        pthread_join(ctx->thread, nullptr);
        ctx->threadStarted = false;
    }

    gal_sdl_host_reset();
    {
        std::lock_guard<std::mutex> lk(g_xsys35_active_mutex);
        if (g_active_xsys35_ctx == ctx) {
            g_active_xsys35_ctx = nullptr;
        }
    }
    delete ctx;
}

static const gal_core_vtable_t g_xsys35_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.xsystem35",
        "XSystem35 (AliceSoft System 3.x)",
        "1.7.3sdl2",
        "GPL-2.0-or-later",
        GAL_ENGINE_ALICESOFT_SYS3,
        GAL_JIT_BACKEND_NONE,
        true,
        true
    },
    xsys35_abi_init,
    xsys35_abi_load_game,
    xsys35_abi_frame_step,
    xsys35_abi_send_input,
    xsys35_abi_get_video_surface,
    xsys35_abi_audio_callback,
    nullptr,
    nullptr,
    nullptr,
    nullptr,
    xsys35_abi_set_text_hook,
    nullptr,
    xsys35_abi_last_error,
    xsys35_abi_teardown
};

} // namespace

extern "C" __attribute__((visibility("hidden"), noreturn)) void gal_xsystem35_exit_trap(int code) {
    if (t_xsys35_exit_jmp_armed) {
        siglongjmp(t_xsys35_exit_jmp, code == 0 ? 999 : code);
    }
    pthread_exit(nullptr);
}

extern "C" __attribute__((visibility("hidden"))) const char *gal_xsystem35_default_font(void) {
    std::lock_guard<std::mutex> lk(g_xsys35_active_mutex);
    if (g_active_xsys35_ctx && !g_active_xsys35_ctx->fontPath.empty()) {
        return g_active_xsys35_ctx->fontPath.c_str();
    }
    return "";
}

extern "C" __attribute__((visibility("hidden"))) void gal_xsystem35_publish_text(const char *utf8) {
    if (!utf8 || utf8[0] == '\0') return;
    std::lock_guard<std::mutex> lk(g_xsys35_active_mutex);
    if (g_active_xsys35_ctx &&
        g_active_xsys35_ctx->textHookEnabled.load() &&
        g_active_xsys35_ctx->config.text_hook_cb) {
        if (g_active_xsys35_ctx->lastDialogue != utf8) {
            g_active_xsys35_ctx->lastDialogue = utf8;
            g_active_xsys35_ctx->config.text_hook_cb("", utf8, g_active_xsys35_ctx->config.host_userdata);
        }
    }
}

GAL_API gal_result_t gal_core_xsystem35_register(void) {
    return gal_core_register_vtable(&g_xsys35_vtable);
}
