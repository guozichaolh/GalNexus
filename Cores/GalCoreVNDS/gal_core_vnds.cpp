#include "gal_core_abi.h"
#include "gal_native_cores.h"
#include "gal_sdl_host.h"

#include "Zero.hpp"
#include "Funcs.hpp"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <pthread.h>
#include <setjmp.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>

extern DataContainer *data;

namespace {

struct GalVNDSContext {
    gal_core_init_config_t config{};
    gal_game_launch_params_t params{};
    std::string rootDir;
    std::string fontPath;
    std::string lastError;

    pthread_t thread{};
    bool threadStarted = false;
    volatile bool finished = false;
    int exitCode = 0;
};

static std::mutex g_vnds_active_mutex;
static GalVNDSContext *g_active_vnds_ctx = nullptr;
static thread_local sigjmp_buf t_vnds_exit_jmp;
static thread_local bool t_vnds_exit_jmp_armed = false;

static bool file_exists(const std::string &path) {
    struct stat st{};
    return !path.empty() && stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

static std::string ensure_trailing_slash(const std::string &p) {
    if (p.empty() || p.back() == '/') return p;
    return p + "/";
}

static std::string resolve_vnds_font(const gal_core_init_config_t &cfg, const gal_game_launch_params_t &params, const std::string &root) {
    if (params.custom_font_path && file_exists(params.custom_font_path)) {
        return params.custom_font_path;
    }
    std::string local = ensure_trailing_slash(root) + "default.ttf";
    if (file_exists(local)) return local;

    if (cfg.font_dir_path && cfg.font_dir_path[0] != '\0') {
        std::string f = ensure_trailing_slash(cfg.font_dir_path) + "default.ttf";
        if (file_exists(f)) return f;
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

static void *vnds_thread_main(void *arg) {
    auto *ctx = static_cast<GalVNDSContext *>(arg);
    t_vnds_exit_jmp_armed = true;

    int jumpStatus = sigsetjmp(t_vnds_exit_jmp, 1);
    if (jumpStatus != 0) {
        ctx->exitCode = (jumpStatus == 999) ? 0 : jumpStatus;
        t_vnds_exit_jmp_armed = false;
        ctx->finished = true;
        return nullptr;
    }

    SDL_SetHint(SDL_HINT_VIDEODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_AUDIODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_RENDER_DRIVER, "software");
    if (!ctx->fontPath.empty()) {
        setenv("GALNEXUS_DEFAULT_FONT", ctx->fontPath.c_str(), 1);
    }

    chdir(ctx->rootDir.c_str());

    Data_PreInit();
    GetData()->ctx = new ContextManager();
    GetData()->vndc_enabled = true;
    GetData()->rendering_mode = 0; /* Software -> GALNEXUS_UpdateWindowFramebuffer */
    GetData()->fullscreen = false;

    Setup();

    FILE *saveFile = fopen("save.scr", "r");
    if (saveFile) {
        fclose(saveFile);
        op_jump(const_cast<char *>("save.scr"), nullptr, true);
    } else {
        op_jump(GetData()->main_scr[0], nullptr, true);
    }

    while (!GetData()->ctx->GetQuit()) {
        Loop();
    }

    delete GetData()->ctx;
    delete GetData();
    data = nullptr;

    t_vnds_exit_jmp_armed = false;
    ctx->finished = true;
    return nullptr;
}

static gal_result_t vnds_abi_init(const gal_core_init_config_t *config, void **out_ctx) {
    if (!config || !out_ctx) return GAL_ERR_INVALID_ARG;
    auto *ctx = new GalVNDSContext();
    ctx->config = *config;
    *out_ctx = ctx;
    return GAL_OK;
}

static gal_result_t vnds_abi_load_game(void *core_ctx, const gal_game_launch_params_t *params) {
    if (!core_ctx || !params || !params->game_root_path) return GAL_ERR_INVALID_ARG;
    auto *ctx = static_cast<GalVNDSContext *>(core_ctx);

    {
        std::lock_guard<std::mutex> lk(g_vnds_active_mutex);
        if (g_active_vnds_ctx != nullptr && g_active_vnds_ctx != ctx) {
            ctx->lastError = "同一时刻仅允许运行一个 VNDS 实例";
            return GAL_ERR_ALREADY_INITIALIZED;
        }
        g_active_vnds_ctx = ctx;
    }

    ctx->params = *params;
    ctx->rootDir = params->game_root_path;
    ctx->fontPath = resolve_vnds_font(ctx->config, *params, ctx->rootDir);
    ctx->finished = false;
    ctx->exitCode = 0;
    gal_sdl_host_reset();

    if (pthread_create(&ctx->thread, nullptr, vnds_thread_main, ctx) != 0) {
        std::lock_guard<std::mutex> lk(g_vnds_active_mutex);
        if (g_active_vnds_ctx == ctx) g_active_vnds_ctx = nullptr;
        ctx->lastError = "创建 VNDS 线程失败";
        return GAL_ERR_RUNTIME_FAULT;
    }
    ctx->threadStarted = true;
    return GAL_OK;
}

static gal_result_t vnds_abi_frame_step(void *core_ctx, double delta_seconds) {
    (void)delta_seconds;
    if (!core_ctx) return GAL_ERR_INVALID_ARG;
    auto *ctx = static_cast<GalVNDSContext *>(core_ctx);
    return ctx->finished ? GAL_ERR_CANCELLED : GAL_OK;
}

static gal_result_t vnds_abi_send_input(void *core_ctx, const gal_input_event_t *event) {
    (void)core_ctx;
    if (!event) return GAL_ERR_INVALID_ARG;

    int gameW = 800;
    int gameH = 600;
    if (data && data->screen_w > 0 && data->screen_h > 0) {
        gameW = data->screen_w;
        gameH = data->screen_h;
    }

    int px = static_cast<int>(event->x * static_cast<float>(gameW));
    int py = static_cast<int>(event->y * static_cast<float>(gameH));
    SDL_Event sdlEv{};

    switch (event->type) {
        case GAL_INPUT_POINTER_DOWN:
            sdlEv.type = SDL_MOUSEBUTTONDOWN;
            sdlEv.button.button = SDL_BUTTON_LEFT;
            sdlEv.button.state = SDL_PRESSED;
            sdlEv.button.x = px;
            sdlEv.button.y = py;
            SDL_PushEvent(&sdlEv);
            return GAL_OK;

        case GAL_INPUT_POINTER_UP:
            sdlEv.type = SDL_MOUSEBUTTONUP;
            sdlEv.button.button = SDL_BUTTON_LEFT;
            sdlEv.button.state = SDL_RELEASED;
            sdlEv.button.x = px;
            sdlEv.button.y = py;
            SDL_PushEvent(&sdlEv);
            return GAL_OK;

        case GAL_INPUT_ACTION:
            if (event->action == GAL_ACTION_CONFIRM) {
                sdlEv.type = SDL_MOUSEBUTTONDOWN;
                sdlEv.button.button = SDL_BUTTON_LEFT;
                sdlEv.button.state = SDL_PRESSED;
                sdlEv.button.x = gameW / 2;
                sdlEv.button.y = gameH / 2;
                SDL_PushEvent(&sdlEv);
                sdlEv.type = SDL_MOUSEBUTTONUP;
                sdlEv.button.state = SDL_RELEASED;
                SDL_PushEvent(&sdlEv);
            } else if (event->action == GAL_ACTION_CANCEL_MENU) {
                sdlEv.type = SDL_KEYDOWN;
                sdlEv.key.keysym.sym = SDLK_ESCAPE;
                SDL_PushEvent(&sdlEv);
            }
            return GAL_OK;

        default:
            return GAL_OK;
    }
}

static gal_result_t vnds_abi_get_video_surface(void *core_ctx, gal_video_surface_t *out_surface) {
    (void)core_ctx;
    if (!out_surface) return GAL_ERR_INVALID_ARG;
    gal_sdl_host_get_latest_frame(out_surface);
    return GAL_OK;
}

static uint32_t vnds_abi_audio_callback(void *core_ctx, float *out_pcm, uint32_t frames, uint32_t rate, uint32_t channels) {
    (void)core_ctx;
    return gal_sdl_host_pull_audio(out_pcm, frames, rate, channels);
}

static const char *vnds_abi_get_last_error(void *core_ctx) {
    if (!core_ctx) return nullptr;
    auto *ctx = static_cast<GalVNDSContext *>(core_ctx);
    return ctx->lastError.empty() ? nullptr : ctx->lastError.c_str();
}

static void vnds_abi_teardown(void *core_ctx) {
    if (!core_ctx) return;
    auto *ctx = static_cast<GalVNDSContext *>(core_ctx);

    if (ctx->threadStarted) {
        if (data && data->ctx) {
            data->ctx->SetQuit();
        }
        SDL_Event quitEv{};
        quitEv.type = SDL_QUIT;
        SDL_PushEvent(&quitEv);
        pthread_join(ctx->thread, nullptr);
        ctx->threadStarted = false;
    }

    if (data) {
        delete data->ctx;
        delete data;
        data = nullptr;
    }
    gal_sdl_host_reset();

    {
        std::lock_guard<std::mutex> lk(g_vnds_active_mutex);
        if (g_active_vnds_ctx == ctx) {
            g_active_vnds_ctx = nullptr;
        }
    }
    delete ctx;
}

static const gal_core_vtable_t g_vnds_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.core.vnds",
        "VNDC (VNDS Native Interpreter)",
        "1.0.0-vndc",
        "MIT",
        GAL_ENGINE_VNDS,
        GAL_JIT_BACKEND_NONE,
        true,
        false
    },
    vnds_abi_init,
    vnds_abi_load_game,
    vnds_abi_frame_step,
    vnds_abi_send_input,
    vnds_abi_get_video_surface,
    vnds_abi_audio_callback,
    nullptr,
    nullptr,
    nullptr,
    nullptr,
    nullptr,
    nullptr,
    vnds_abi_get_last_error,
    vnds_abi_teardown
};

} // namespace

extern "C" __attribute__((visibility("hidden"), noreturn)) void gal_vnds_exit_trap(int code) {
    if (t_vnds_exit_jmp_armed) {
        siglongjmp(t_vnds_exit_jmp, code == 0 ? 999 : code);
    }
    pthread_exit(nullptr);
}

GAL_API gal_result_t gal_core_vnds_register(void) {
    return gal_core_register_vtable(&g_vnds_vtable);
}
