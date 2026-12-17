#include "gal_core_abi.h"
#include "gal_encoding.h"
#include "gal_media.h"
#include "gal_native_cores.h"
#include "gal_sdl_host.h"

#include "ONScripter.h"
#include "gbk2utf16.h"
#include "sjis2utf16.h"

#include <SDL2/SDL.h>
#include <luajit.h>

#include <cctype>
#include <chrono>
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

/* Global state expected by upstream OnscripterYuri translation units (hidden visibility). */
ONScripter ons;
Coding2UTF16 *coding2utf16 = nullptr;
std::string g_stdoutpath = "ons_stdout.txt";
std::string g_stderrpath = "ons_stderr.txt";

namespace {

class GalONScripter final : public ONScripter {
public:
    void applyLuaJITMode(bool enableJIT) {
        if (lua_handler.state) {
            int mode = LUAJIT_MODE_ENGINE | (enableJIT ? LUAJIT_MODE_ON : LUAJIT_MODE_OFF);
            luaJIT_setmode(lua_handler.state, 0, mode);
        }
    }

    int logicalWidth() {
        return getWidth() > 0 ? getWidth() : 800;
    }

    int logicalHeight() {
        return getHeight() > 0 ? getHeight() : 600;
    }

    unsigned long archiveFileLength(const char *name) {
        return script_h.cBR ? script_h.cBR->getFileLength(name) : 0;
    }

    unsigned long readArchiveFile(const char *name, unsigned char *buf) {
        return script_h.cBR ? script_h.cBR->getFile(name, buf) : 0;
    }
};

struct GalONSContext {
    gal_core_init_config_t config{};
    gal_game_launch_params_t params{};
    std::string rootDir;
    std::string saveDir;
    std::string cacheDir;
    std::string fontPath;
    std::string encodingOverride;
    std::string lastError;

    GalONScripter *engine = nullptr;
    pthread_t thread{};
    bool threadStarted = false;
    volatile bool exitRequested = false;
    volatile bool finished = false;
    int exitCode = 0;
    std::mutex mutex;
};

static std::mutex g_ons_active_mutex;
static GalONSContext *g_active_ons_ctx = nullptr;
static thread_local sigjmp_buf t_ons_exit_jmp;
static thread_local bool t_ons_exit_jmp_armed = false;

static void ons_log(GalONSContext *ctx, gal_log_level_t lvl, const std::string &msg) {
    if (ctx && ctx->config.log_cb) {
        ctx->config.log_cb(lvl, "galnexus.core.onscripter", msg.c_str(), ctx->config.host_userdata);
    }
}

static bool file_exists(const std::string &path) {
    struct stat st{};
    return !path.empty() && stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

static std::string ensure_trailing_slash(const std::string &p) {
    if (p.empty() || p.back() == '/') return p;
    return p + "/";
}

static std::string resolve_ons_font(const gal_core_init_config_t &cfg, const gal_game_launch_params_t &params, const std::string &root) {
    if (params.custom_font_path && file_exists(params.custom_font_path)) {
        return params.custom_font_path;
    }
    const std::string rootSlash = ensure_trailing_slash(root);
    const char *localCandidates[] = { "default.ttf", "default.ttc", "default.otf", "font.ttf", "simhei.ttf" };
    for (const char *rel : localCandidates) {
        std::string full = rootSlash + rel;
        if (file_exists(full)) return full;
    }
    if (cfg.font_dir_path && cfg.font_dir_path[0] != '\0') {
        std::string fontDir = ensure_trailing_slash(cfg.font_dir_path);
        const char *bundleCandidates[] = { "default.ttf", "NotoSansCJK.ttc", "SourceHanSans.ttc" };
        for (const char *rel : bundleCandidates) {
            std::string full = fontDir + rel;
            if (file_exists(full)) return full;
        }
    }
    const char *iosFonts[] = {
        "/System/Library/Fonts/LanguageSupport/PingFang.ttc",
        "/System/Library/Fonts/Core/HiraginoSansGB.ttc",
        "/System/Library/Fonts/CoreAddition/HeitiSC.ttc"
    };
    for (const char *sysFont : iosFonts) {
        if (file_exists(sysFont)) return sysFont;
    }
    return "";
}

static void configure_coding2utf16(const std::string &root, const std::string &encodingOpt) {
    delete coding2utf16;
    coding2utf16 = nullptr;

    auto ieq = [](const std::string &a, const char *b) -> bool {
        if (a.size() != strlen(b)) return false;
        for (size_t i = 0; i < a.size(); ++i) {
            if (std::tolower(static_cast<unsigned char>(a[i])) != std::tolower(static_cast<unsigned char>(b[i]))) {
                return false;
            }
        }
        return true;
    };

    if (ieq(encodingOpt, "SHIFT-JIS") || ieq(encodingOpt, "SHIFT_JIS") || ieq(encodingOpt, "CP932")) {
        coding2utf16 = new SJIS2UTF16();
        return;
    }
    if (ieq(encodingOpt, "UTF-8")) {
        coding2utf16 = new GBK2UTF16();
        coding2utf16->force_utf8 = true;
        return;
    }
    if (ieq(encodingOpt, "GB18030") || ieq(encodingOpt, "GBK")) {
        coding2utf16 = new GBK2UTF16();
        return;
    }

    const std::string rootSlash = ensure_trailing_slash(root);
    const char *scripts[] = { "0.utf", "00.utf", "0.txt", "00.txt", "nscript.txt" };
    for (const char *name : scripts) {
        std::string full = rootSlash + name;
        FILE *f = fopen(full.c_str(), "rb");
        if (!f) continue;
        std::vector<uint8_t> sample(16384);
        size_t n = fread(sample.data(), 1, sample.size(), f);
        fclose(f);
        if (n == 0) continue;

        gal_encoding_result_t res{};
        gal_encoding_detect(sample.data(), n, &res);
        if (res.encoding == GAL_ENC_SHIFT_JIS || res.encoding == GAL_ENC_EUC_JP) {
            coding2utf16 = new SJIS2UTF16();
            return;
        }
        if (res.encoding == GAL_ENC_UTF8) {
            coding2utf16 = new GBK2UTF16();
            coding2utf16->force_utf8 = true;
            return;
        }
        break;
    }
    coding2utf16 = new GBK2UTF16();
}

static void *ons_thread_main(void *arg) {
    auto *ctx = static_cast<GalONSContext *>(arg);
    t_ons_exit_jmp_armed = true;

    int jumpStatus = sigsetjmp(t_ons_exit_jmp, 1);
    if (jumpStatus != 0) {
        ctx->exitCode = (jumpStatus == 999) ? 0 : jumpStatus;
        t_ons_exit_jmp_armed = false;
        ctx->finished = true;
        return nullptr;
    }

    SDL_SetHint(SDL_HINT_VIDEODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_AUDIODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_RENDER_DRIVER, "software");

    chdir(ctx->rootDir.c_str());

    if (!ctx->cacheDir.empty()) {
        std::string cSlash = ensure_trailing_slash(ctx->cacheDir);
        g_stdoutpath = cSlash + "ons_stdout.txt";
        g_stderrpath = cSlash + "ons_stderr.txt";
    }

    configure_coding2utf16(ctx->rootDir, ctx->encodingOverride);

    auto *ons = new GalONScripter();
    {
        std::lock_guard<std::mutex> lk(ctx->mutex);
        ctx->engine = ons;
    }

    std::string rootSlash = ensure_trailing_slash(ctx->rootDir);
    ons->setArchivePath(rootSlash.c_str());
    if (!ctx->saveDir.empty()) {
        ons->setSaveDir(ensure_trailing_slash(ctx->saveDir).c_str());
    }
    if (!ctx->fontPath.empty()) {
        ons->setFontFile(ctx->fontPath.c_str());
    }
    ons->setFontCache();
    ons->enableButtonShortCut();

    if (ons->openScript() != 0) {
        ons_log(ctx, GAL_LOG_ERROR, "ONScripter openScript() failed for " + ctx->rootDir);
        ctx->lastError = "无法打开 ONScripter 脚本（nscript.dat / 0.txt）";
        t_ons_exit_jmp_armed = false;
        ctx->finished = true;
        return nullptr;
    }

    if (ons->init() != 0) {
        ons_log(ctx, GAL_LOG_ERROR, "ONScripter init() failed");
        ctx->lastError = "ONScripter 初始化失败（请检查字体或资源完整性）";
        t_ons_exit_jmp_armed = false;
        ctx->finished = true;
        return nullptr;
    }

    ons->applyLuaJITMode(ctx->config.jit_available && ctx->config.jit_enabled);
    ons_log(ctx, GAL_LOG_INFO, "ONScripter started cleanly.");

    ons->executeLabel();

    t_ons_exit_jmp_armed = false;
    ctx->finished = true;
    return nullptr;
}

static SDL_Keycode map_action_to_key(gal_action_t act, bool *outIsMouse, Uint8 *outMouseBtn) {
    *outIsMouse = false;
    *outMouseBtn = 0;
    switch (act) {
        case GAL_ACTION_CONFIRM: return SDLK_RETURN;
        case GAL_ACTION_CANCEL_MENU: return SDLK_ESCAPE;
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

static gal_result_t ons_abi_init(const gal_core_init_config_t *config, void **out_ctx) {
    if (!config || !out_ctx) return GAL_ERR_INVALID_ARG;
    auto *ctx = new GalONSContext();
    ctx->config = *config;
    if (config->save_dir_path) ctx->saveDir = config->save_dir_path;
    if (config->cache_dir_path) ctx->cacheDir = config->cache_dir_path;
    if (config->default_encoding) ctx->encodingOverride = config->default_encoding;
    *out_ctx = ctx;
    return GAL_OK;
}

static gal_result_t ons_abi_load_game(void *core_ctx, const gal_game_launch_params_t *params) {
    if (!core_ctx || !params || !params->game_root_path) return GAL_ERR_INVALID_ARG;
    auto *ctx = static_cast<GalONSContext *>(core_ctx);

    {
        std::lock_guard<std::mutex> gLk(g_ons_active_mutex);
        if (g_active_ons_ctx != nullptr && g_active_ons_ctx != ctx) {
            ctx->lastError = "同一时刻仅允许运行一个原生引擎实例";
            return GAL_ERR_ALREADY_INITIALIZED;
        }
        g_active_ons_ctx = ctx;
    }

    ctx->params = *params;
    ctx->rootDir = params->game_root_path;
    if (params->encoding_override && params->encoding_override[0] != '\0') {
        ctx->encodingOverride = params->encoding_override;
    }
    ctx->fontPath = resolve_ons_font(ctx->config, *params, ctx->rootDir);
    ctx->exitRequested = false;
    ctx->finished = false;
    ctx->exitCode = 0;
    gal_sdl_host_reset();

    if (pthread_create(&ctx->thread, nullptr, ons_thread_main, ctx) != 0) {
        std::lock_guard<std::mutex> gLk(g_ons_active_mutex);
        if (g_active_ons_ctx == ctx) g_active_ons_ctx = nullptr;
        ctx->lastError = "创建 ONScripter 线程失败";
        return GAL_ERR_RUNTIME_FAULT;
    }
    ctx->threadStarted = true;
    return GAL_OK;
}

static gal_result_t ons_abi_frame_step(void *core_ctx, double delta_seconds) {
    (void)delta_seconds;
    if (!core_ctx) return GAL_ERR_INVALID_ARG;
    auto *ctx = static_cast<GalONSContext *>(core_ctx);
    if (ctx->finished) {
        return ctx->lastError.empty() ? GAL_ERR_CANCELLED : GAL_ERR_RUNTIME_FAULT;
    }
    return GAL_OK;
}

static gal_result_t ons_abi_send_input(void *core_ctx, const gal_input_event_t *event) {
    if (!core_ctx || !event) return GAL_ERR_INVALID_ARG;
    auto *ctx = static_cast<GalONSContext *>(core_ctx);

    int gameW = 800;
    int gameH = 600;
    {
        std::lock_guard<std::mutex> lk(ctx->mutex);
        if (ctx->engine) {
            gameW = ctx->engine->logicalWidth();
            gameH = ctx->engine->logicalHeight();
        }
    }

    SDL_Event sdlEv{};
    int px = static_cast<int>(event->x * static_cast<float>(gameW));
    int py = static_cast<int>(event->y * static_cast<float>(gameH));
    if (px < 0) px = 0;
    if (px >= gameW) px = gameW - 1;
    if (py < 0) py = 0;
    if (py >= gameH) py = gameH - 1;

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
            bool isMouse = false;
            Uint8 btn = 0;
            SDL_Keycode key = map_action_to_key(event->action, &isMouse, &btn);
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

static gal_result_t ons_abi_get_video_surface(void *core_ctx, gal_video_surface_t *out_surface) {
    (void)core_ctx;
    if (!out_surface) return GAL_ERR_INVALID_ARG;
    gal_sdl_host_get_latest_frame(out_surface);
    return GAL_OK;
}

static uint32_t ons_abi_audio_callback(void *core_ctx, float *out_pcm, uint32_t frames, uint32_t rate, uint32_t channels) {
    (void)core_ctx;
    return gal_sdl_host_pull_audio(out_pcm, frames, rate, channels);
}

static void ons_abi_notify_jit_changed(void *core_ctx, bool avail, bool enabled, uint32_t limit_mb) {
    (void)limit_mb;
    if (!core_ctx) return;
    auto *ctx = static_cast<GalONSContext *>(core_ctx);
    ctx->config.jit_available = avail;
    ctx->config.jit_enabled = enabled;
    std::lock_guard<std::mutex> lk(ctx->mutex);
    if (ctx->engine) {
        ctx->engine->applyLuaJITMode(avail && enabled);
    }
}

static const char *ons_abi_get_last_error(void *core_ctx) {
    if (!core_ctx) return "";
    auto *ctx = static_cast<GalONSContext *>(core_ctx);
    return ctx->lastError.empty() ? nullptr : ctx->lastError.c_str();
}

static void ons_abi_teardown(void *core_ctx) {
    if (!core_ctx) return;
    auto *ctx = static_cast<GalONSContext *>(core_ctx);
    ctx->exitRequested = true;

    if (ctx->threadStarted) {
        SDL_Event quitEv{};
        quitEv.type = SDL_QUIT;
        SDL_PushEvent(&quitEv);
        pthread_join(ctx->thread, nullptr);
        ctx->threadStarted = false;
    }

    {
        std::lock_guard<std::mutex> lk(ctx->mutex);
        delete ctx->engine;
        ctx->engine = nullptr;
    }
    delete coding2utf16;
    coding2utf16 = nullptr;
    gal_sdl_host_reset();

    {
        std::lock_guard<std::mutex> gLk(g_ons_active_mutex);
        if (g_active_ons_ctx == ctx) {
            g_active_ons_ctx = nullptr;
        }
    }
    delete ctx;
}

static const gal_core_vtable_t g_ons_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.core.onscripter",
        "ONScripter-Yuri (NScripter / Ponscripter / NSLua)",
        "0.7.4-yuri",
        "GPL-2.0-only",
        GAL_ENGINE_ONSCRIPTER,
        GAL_JIT_BACKEND_LUAJIT,
        true,
        false
    },
    ons_abi_init,
    ons_abi_load_game,
    ons_abi_frame_step,
    ons_abi_send_input,
    ons_abi_get_video_surface,
    ons_abi_audio_callback,
    nullptr,
    nullptr,
    nullptr,
    ons_abi_notify_jit_changed,
    nullptr,
    nullptr,
    ons_abi_get_last_error,
    ons_abi_teardown
};

static const gal_core_vtable_t g_pons_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.core.ponscripter",
        "Ponscripter-Compat (ONS-Yuri)",
        "0.7.4-yuri",
        "GPL-2.0-only",
        GAL_ENGINE_PONSCRIPTER,
        GAL_JIT_BACKEND_LUAJIT,
        true,
        false
    },
    ons_abi_init,
    ons_abi_load_game,
    ons_abi_frame_step,
    ons_abi_send_input,
    ons_abi_get_video_surface,
    ons_abi_audio_callback,
    nullptr,
    nullptr,
    nullptr,
    ons_abi_notify_jit_changed,
    nullptr,
    nullptr,
    ons_abi_get_last_error,
    ons_abi_teardown
};

} // namespace

extern "C" __attribute__((visibility("hidden"), noreturn)) void gal_ons_exit_trap(int code) {
    if (t_ons_exit_jmp_armed) {
        siglongjmp(t_ons_exit_jmp, code == 0 ? 999 : code);
    }
    pthread_exit(nullptr);
}

/* Synchronous FFmpeg archive/loose video playback hook called by ONScripter_sound.cpp */
extern "C" __attribute__((visibility("hidden"))) int gal_ons_play_archive_video(
    const char *archive_path,
    const char *filename,
    bool click_flag,
    bool loop_flag
) {
    if (!filename || filename[0] == '\0') return 0;

    std::string loosePath = (archive_path ? std::string(archive_path) : std::string()) + filename;
    std::string tempPath;
    std::string mediaPath;

    if (file_exists(loosePath)) {
        mediaPath = loosePath;
    } else {
        std::lock_guard<std::mutex> gLk(g_ons_active_mutex);
        GalONSContext *ctx = g_active_ons_ctx;
        if (ctx && ctx->engine) {
            unsigned long len = ctx->engine->archiveFileLength(filename);
            if (len > 0) {
                std::vector<unsigned char> buf(len);
                unsigned long got = ctx->engine->readArchiveFile(filename, buf.data());
                if (got > 0) {
                    std::string dir = ctx->cacheDir.empty() ? "/tmp" : ctx->cacheDir;
                    tempPath = ensure_trailing_slash(dir) + "ons_tmp_movie.bin";
                    FILE *fp = fopen(tempPath.c_str(), "wb");
                    if (fp) {
                        fwrite(buf.data(), 1, got, fp);
                        fclose(fp);
                        mediaPath = tempPath;
                    }
                }
            }
        }
    }

    if (mediaPath.empty()) {
        return 0;
    }

    gal_media_decoder_t *dec = nullptr;
    if (gal_media_open(mediaPath.c_str(), &dec) != GAL_OK || !dec) {
        if (!tempPath.empty()) unlink(tempPath.c_str());
        return 0;
    }

    gal_media_info_t info{};
    gal_media_get_info(dec, &info);
    if (!info.has_video || info.width == 0 || info.height == 0) {
        gal_media_close(&dec);
        if (!tempPath.empty()) unlink(tempPath.c_str());
        return 0;
    }

    std::vector<uint8_t> rgba(static_cast<size_t>(info.width) * static_cast<size_t>(info.height) * 4u);
    auto audioPull = [](float *out_pcm, uint32_t frames, uint32_t rate, uint32_t ch, void *ud) -> uint32_t {
        (void)rate;
        (void)ch;
        auto *d = static_cast<gal_media_decoder_t *>(ud);
        uint32_t readFrames = 0;
        bool eof = false;
        gal_media_read_audio_pcm(d, out_pcm, frames, &readFrames, &eof);
        return readFrames;
    };

    if (info.has_audio) {
        gal_sdl_host_set_audio_provider(audioPull, dec);
    }

    const double frameDuration = (info.fps > 1.0 && info.fps <= 120.0) ? (1.0 / info.fps) : (1.0 / 30.0);
    bool cancelled = false;

    do {
        gal_media_seek(dec, 0.0);
        for (;;) {
            auto t0 = std::chrono::steady_clock::now();
            double pts = 0.0;
            bool eof = false;
            if (gal_media_read_video_rgba(dec, rgba.data(), rgba.size(), &pts, &eof) != GAL_OK || eof) {
                break;
            }
            gal_sdl_host_submit_frame(rgba.data(), info.width, info.height, info.width * 4u, GAL_PIXEL_FORMAT_RGBA8888);

            SDL_Event ev;
            while (SDL_PollEvent(&ev)) {
                if (ev.type == SDL_QUIT) {
                    cancelled = true;
                    break;
                }
                if (click_flag && (ev.type == SDL_MOUSEBUTTONDOWN || ev.type == SDL_KEYDOWN)) {
                    cancelled = true;
                    break;
                }
            }
            if (cancelled) break;

            auto elapsed = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
            if (elapsed < frameDuration) {
                useconds_t sleepUs = static_cast<useconds_t>((frameDuration - elapsed) * 1000000.0);
                usleep(sleepUs);
            }
        }
    } while (loop_flag && !cancelled);

    if (info.has_audio) {
        gal_sdl_host_set_audio_provider(nullptr, nullptr);
    }
    gal_media_close(&dec);
    if (!tempPath.empty()) {
        unlink(tempPath.c_str());
    }
    return 0;
}

GAL_API gal_result_t gal_core_ons_register(void) {
    gal_result_t rc = gal_core_register_vtable(&g_ons_vtable);
    if (rc != GAL_OK) {
        return rc;
    }
    return gal_core_register_vtable(&g_pons_vtable);
}
