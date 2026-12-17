#include "gal_archive.h"
#include "gal_core_abi.h"
#include "gal_native_cores.h"
#include "gal_sdl_host.h"

#include <GLES3/gl3.h>
#define SDL_MAIN_HANDLED
#include <SDL2/SDL.h>
#include <al.h>
#include <alc.h>
#include <physfs.h>
#include <ruby.h>
#include <ruby/encoding.h>

#include <atomic>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <queue>
#include <string>
#include <sys/stat.h>
#include <thread>
#include <unistd.h>
#include <vector>

extern int gal_mkxpz_main(int argc, char *argv[]);
int gal_mkxpz_ruby_boot_if_needed(bool yjit_enabled, uint32_t yjit_cache_mb, std::string &err_out);
void gal_mkxpz_ruby_run_on_vm_thread(void (*fn)(void *), void *ud);
uint32_t gal_mkxpz_get_yjit_cache_mb(void);
void gal_mkxpz_on_error(const char *msg);
void gal_mkxpz_on_text(const char *text);

namespace {

struct GalMkxpContext {
    gal_core_init_config_t config{};
    gal_game_launch_params_t params{};
    std::string rootDir;
    std::string saveDir;
    std::string cacheDir;
    std::string stdlibDir;
    std::string lastError;
    std::string lastText;

    std::atomic<bool> jitAvailable{false};
    std::atomic<bool> jitEnabled{false};
    std::atomic<uint32_t> jitCacheLimitMB{32};
    std::atomic<bool> textHookEnabled{true};
    std::atomic<bool> finished{false};
    std::thread workerThread;
    bool workerStarted = false;
};

static std::mutex g_mkxp_active_mutex;
static GalMkxpContext *g_active_mkxp_ctx = nullptr;

/* ==== Persistent Singleton Ruby 3.3 VM Executor ==== */
struct RubyTask {
    void (*fn)(void *);
    void *ud;
    std::mutex mu;
    std::condition_variable cv;
    bool done = false;
};

static std::mutex g_ruby_q_mu;
static std::condition_variable g_ruby_q_cv;
static std::queue<RubyTask *> g_ruby_q;
static std::once_flag g_ruby_executor_once;
static bool g_ruby_vm_booted = false;
static bool g_ruby_boot_ok = false;
static std::string g_ruby_boot_error;

static void ruby_executor_loop() {
    char arg0[] = "mkxp-z";
    char *sysArgv[] = {arg0, nullptr};
    char **sysArgvPtr = sysArgv;
    int sysArgc = 1;
    ruby_sysinit(&sysArgc, &sysArgvPtr);
    RUBY_INIT_STACK;

    while (true) {
        RubyTask *task = nullptr;
        {
            std::unique_lock<std::mutex> lk(g_ruby_q_mu);
            g_ruby_q_cv.wait(lk, [] { return !g_ruby_q.empty(); });
            task = g_ruby_q.front();
            g_ruby_q.pop();
        }
        if (task && task->fn) {
            task->fn(task->ud);
        }
        if (task) {
            std::lock_guard<std::mutex> tlk(task->mu);
            task->done = true;
            task->cv.notify_one();
        }
    }
}

static void ensure_ruby_executor_started() {
    std::call_once(g_ruby_executor_once, [] {
        std::thread(ruby_executor_loop).detach();
    });
}

static void mkxp_log(GalMkxpContext *ctx, gal_log_level_t lvl, const std::string &msg) {
    if (ctx && ctx->config.log_cb) {
        ctx->config.log_cb(lvl, "galnexus.mkxp_z", msg.c_str(), ctx->config.host_userdata);
    }
}

static bool file_exists(const std::string &path) {
    struct stat st{};
    return !path.empty() && ::stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

static bool dir_exists(const std::string &path) {
    struct stat st{};
    return !path.empty() && ::stat(path.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

static bool ensure_ruby_stdlib_extracted(GalMkxpContext *ctx) {
    std::string marker = ctx->stdlibDir + "/rbconfig.rb";
    if (file_exists(marker)) {
        return true;
    }
    const char *zipPath = ::getenv("GALNEXUS_RUBY_STDLIB_ZIP");
    if (!zipPath || !file_exists(zipPath)) {
        ctx->lastError = "GALNEXUS_RUBY_STDLIB_ZIP not set or missing ruby_stdlib.zip";
        return false;
    }
    char errBuf[256]{};
    if (gal_archive_extract_stream(zipPath, ctx->stdlibDir.c_str(), nullptr, nullptr, nullptr, errBuf, sizeof(errBuf)) != GAL_OK) {
        ctx->lastError = std::string("Failed extracting ruby_stdlib.zip: ") + errBuf;
        return false;
    }
    return true;
}

struct SelftestRubyArgs {
    bool yjitEnabled;
    uint32_t yjitCacheMB;
    std::string stdlibDir;
    bool ok = false;
    std::string error;
    std::string report;
};

static void selftest_ruby_fn(void *raw) {
    auto *a = static_cast<SelftestRubyArgs *>(raw);
    std::string bootErr;
    if (gal_mkxpz_ruby_boot_if_needed(a->yjitEnabled, a->yjitCacheMB, bootErr) != 0) {
        a->ok = false;
        a->error = bootErr.empty() ? "Failed to boot embedded Ruby 3.3 VM" : bootErr;
        return;
    }
    if (!a->stdlibDir.empty()) {
        std::string addPathExpr = "$:.unshift(\"" + a->stdlibDir + "\") unless $:.include?(\"" + a->stdlibDir + "\")";
        int st = 0;
        rb_eval_string_protect(addPathExpr.c_str(), &st);
    }

    int state = 0;
    const char *code =
        "require 'zlib'\n"
        "crc = Zlib.crc32('GalNexus')\n"
        "yjit_def = defined?(RubyVM::YJIT) ? RubyVM::YJIT.enabled?.to_s : 'absent'\n"
        "\"#{RUBY_VERSION}|#{crc}|#{yjit_def}\"";
    VALUE res = rb_eval_string_protect(code, &state);
    if (state != 0 || NIL_P(res)) {
        a->ok = false;
        VALUE exc = rb_errinfo();
        if (!NIL_P(exc)) {
            VALUE str = rb_obj_as_string(exc);
            a->error = std::string("Embedded Ruby 3.3 exception: ") + (NIL_P(str) ? "unknown" : StringValueCStr(str));
            rb_set_errinfo(Qnil);
        } else {
            a->error = "Embedded Ruby 3.3 evaluation failed during selftest";
        }
        return;
    }
    a->report = StringValueCStr(res);
    a->ok = (a->report.find("3.3.") != std::string::npos);
}

static bool run_mkxpz_selftest(GalMkxpContext *ctx) {
    if (!ensure_ruby_stdlib_extracted(ctx)) {
        return false;
    }

    // 1. Real embedded Ruby 3.3 VM check (with Zlib static extension & RubyVM::YJIT probe)
    SelftestRubyArgs rargs;
    rargs.yjitEnabled = ctx->jitAvailable.load() && ctx->jitEnabled.load();
    rargs.yjitCacheMB = ctx->jitCacheLimitMB.load();
    rargs.stdlibDir = ctx->stdlibDir;
    gal_mkxpz_ruby_run_on_vm_thread(selftest_ruby_fn, &rargs);
    if (!rargs.ok) {
        ctx->lastError = rargs.error;
        return false;
    }

    // 2. Real PhysFS init/deinit check
    if (!PHYSFS_init("galnexus_mkxpz")) {
        ctx->lastError = "PHYSFS_init failed during mkxp-z selftest";
        return false;
    }
    PHYSFS_deinit();

    // 3. Real OpenAL-Soft (SDL2 / Null backend) device check
    ::setenv("ALSOFT_DRIVERS", "sdl,null", 1);
    ALCdevice *alcDev = alcOpenDevice(nullptr);
    if (!alcDev) {
        ctx->lastError = "OpenAL-Soft alcOpenDevice failed";
        return false;
    }
    ALCcontext *alcCtx = alcCreateContext(alcDev, nullptr);
    if (!alcCtx) {
        alcCloseDevice(alcDev);
        ctx->lastError = "OpenAL-Soft alcCreateContext failed";
        return false;
    }
    alcMakeContextCurrent(nullptr);
    alcDestroyContext(alcCtx);
    alcCloseDevice(alcDev);

    // 4. Real ANGLE Metal GLES 2.0/3.0 context & SwapWindow check
    SDL_SetMainReady();
    SDL_SetHint(SDL_HINT_VIDEODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_AUDIODRIVER, "galnexus");
    if (SDL_Init(SDL_INIT_VIDEO) < 0) {
        ctx->lastError = std::string("SDL_Init(VIDEO) failed: ") + SDL_GetError();
        return false;
    }
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_ES);
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 2);
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 0);

    SDL_Window *win = SDL_CreateWindow(
        "mkxp-z-Selftest",
        SDL_WINDOWPOS_UNDEFINED,
        SDL_WINDOWPOS_UNDEFINED,
        544,
        416,
        SDL_WINDOW_OPENGL | SDL_WINDOW_SHOWN
    );
    if (!win) {
        ctx->lastError = std::string("SDL_CreateWindow(OPENGL) failed: ") + SDL_GetError();
        SDL_Quit();
        return false;
    }
    SDL_GLContext glCtx = SDL_GL_CreateContext(win);
    if (!glCtx) {
        ctx->lastError = std::string("SDL_GL_CreateContext(ANGLE Metal) failed: ") + SDL_GetError();
        SDL_DestroyWindow(win);
        SDL_Quit();
        return false;
    }
    glViewport(0, 0, 544, 416);
    glClearColor(0.24f, 0.72f, 0.88f, 1.0f);
    glClear(GL_COLOR_BUFFER_BIT);
    SDL_GL_SwapWindow(win);

    SDL_GL_DeleteContext(glCtx);
    SDL_DestroyWindow(win);
    SDL_Quit();

    gal_video_surface_t surf{};
    if (!gal_sdl_host_get_latest_frame(&surf) || surf.width != 544 || surf.height != 416 || !surf.pixel_buffer) {
        ctx->lastError = "mkxp-z ANGLE Metal frame readback failed";
        return false;
    }

    if (ctx->textHookEnabled.load() && ctx->config.text_hook_cb) {
        ctx->config.text_hook_cb("", "mkxp-z Ruby 3.3 Ready", ctx->config.host_userdata);
    }
    mkxp_log(ctx, GAL_LOG_INFO, "mkxp-z selftest passed: " + rargs.report);
    return true;
}

static std::string json_escape(const std::string &input) {
    std::string out;
    out.reserve(input.size() + 8);
    for (char c : input) {
        switch (c) {
        case '\\': out += "\\\\"; break;
        case '"': out += "\\\""; break;
        case '\n': out += "\\n"; break;
        case '\r': out += "\\r"; break;
        case '\t': out += "\\t"; break;
        default: out += c; break;
        }
    }
    return out;
}

static void write_runtime_mkxp_json(GalMkxpContext *ctx) {
    std::string confPath = ctx->cacheDir + "/mkxp.json";
    if (FILE *fp = std::fopen(confPath.c_str(), "wb")) {
        bool enableYjit = ctx->jitAvailable.load() && ctx->jitEnabled.load();
        std::fprintf(
            fp,
            "{\n"
            "  \"gameFolder\": \"%s\",\n"
            "  \"dataPathOrg\": \".\",\n"
            "  \"dataPathApp\": \"GalNexusSave\",\n"
            "  \"YJITEnable\": %s,\n"
            "  \"JITEnable\": false,\n"
            "  \"maxTextureSize\": 2048,\n"
            "  \"rubyLoadpath\": [\"%s\", \"%s\"]\n"
            "}\n",
            json_escape(ctx->rootDir).c_str(),
            enableYjit ? "true" : "false",
            json_escape(ctx->stdlibDir).c_str(),
            json_escape(ctx->rootDir).c_str()
        );
        std::fclose(fp);
    }
}

static void mkxpz_worker_main(GalMkxpContext *ctx) {
    SDL_SetMainReady();
    SDL_SetHint(SDL_HINT_VIDEODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_AUDIODRIVER, "galnexus");
    SDL_setenv("SDL_VIDEODRIVER", "galnexus", 1);
    SDL_setenv("SDL_AUDIODRIVER", "galnexus", 1);
    SDL_setenv("SDL_OPENGL_ES_DRIVER", "1", 1);
    ::setenv("ANGLE_DEFAULT_PLATFORM", "metal", 1);
    ::setenv("ALSOFT_DRIVERS", "sdl,null", 1);

    if (!ctx->saveDir.empty()) {
        ::setenv("HOME", ctx->saveDir.c_str(), 1);
    }
    write_runtime_mkxp_json(ctx);
    ::chdir(ctx->cacheDir.c_str());

    char arg0[] = "mkxp-z";
    char *argv[] = {arg0, nullptr};
    gal_mkxpz_main(1, argv);
    ctx->finished.store(true);
}

static gal_result_t mkxp_abi_init(const gal_core_init_config_t *config, void **out_ctx) {
    if (!config || !out_ctx) return GAL_ERR_INVALID_ARG;
    if (config->abi_version != GAL_CORE_ABI_VERSION) return GAL_ERR_ABI_MISMATCH;

    auto *ctx = new GalMkxpContext();
    ctx->config = *config;
    ctx->saveDir = config->save_dir_path ? config->save_dir_path : "/tmp";
    ctx->cacheDir = config->cache_dir_path ? config->cache_dir_path : "/tmp";
    ctx->stdlibDir = ctx->cacheDir + "/ruby_stdlib";
    ctx->jitAvailable.store(config->jit_available);
    ctx->jitEnabled.store(config->jit_enabled);
    uint32_t limit = config->jit_code_cache_limit_mb;
    if (limit < 16) limit = 32;
    if (limit > 128) limit = 128;
    ctx->jitCacheLimitMB.store(limit);

    *out_ctx = ctx;
    mkxp_log(ctx, GAL_LOG_INFO, "Initialized GalCoreMkxpZ (mkxp-z + Ruby 3.3 + ANGLE Metal)");
    return GAL_OK;
}

static gal_result_t mkxp_abi_load_game(void *core_ctx, const gal_game_launch_params_t *params) {
    auto *ctx = static_cast<GalMkxpContext *>(core_ctx);
    if (!ctx || !params || !params->game_root_path) return GAL_ERR_INVALID_ARG;

    ctx->params = *params;
    ctx->rootDir = params->game_root_path;
    ctx->finished.store(false);
    gal_sdl_host_reset();

    if (ctx->rootDir == "__selftest__" ||
        (params->entry_file_path && std::strcmp(params->entry_file_path, "selftest") == 0)) {
        return run_mkxpz_selftest(ctx) ? GAL_OK : GAL_ERR_GAME_LOAD_FAILED;
    }

    if (!dir_exists(ctx->rootDir)) {
        ctx->lastError = "RPG Maker game directory not found: " + ctx->rootDir;
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    ensure_ruby_stdlib_extracted(ctx);

    {
        std::lock_guard<std::mutex> lk(g_mkxp_active_mutex);
        if (g_active_mkxp_ctx && g_active_mkxp_ctx != ctx) {
            ctx->lastError = "Another mkxp-z instance is still active";
            return GAL_ERR_ALREADY_INITIALIZED;
        }
        g_active_mkxp_ctx = ctx;
    }

    ctx->workerStarted = true;
    ctx->workerThread = std::thread(mkxpz_worker_main, ctx);
    return GAL_OK;
}

static gal_result_t mkxp_abi_frame_step(void *core_ctx, double delta_seconds) {
    (void)delta_seconds;
    auto *ctx = static_cast<GalMkxpContext *>(core_ctx);
    if (!ctx) return GAL_ERR_INVALID_ARG;
    SDL_PumpEvents();
    return GAL_OK;
}

static gal_result_t mkxp_abi_send_input(void *core_ctx, const gal_input_event_t *event) {
    auto *ctx = static_cast<GalMkxpContext *>(core_ctx);
    if (!ctx || !event) return GAL_ERR_INVALID_ARG;

    SDL_Event ev{};
    switch (event->type) {
    case GAL_INPUT_POINTER_DOWN:
    case GAL_INPUT_POINTER_MOVE:
    case GAL_INPUT_POINTER_UP: {
        int w = 640;
        int h = 480;
        gal_video_surface_t surf{};
        if (gal_sdl_host_get_latest_frame(&surf) && surf.width > 0 && surf.height > 0) {
            w = static_cast<int>(surf.width);
            h = static_cast<int>(surf.height);
        }
        const int px = static_cast<int>(event->x * static_cast<float>(w));
        const int py = static_cast<int>(event->y * static_cast<float>(h));
        if (event->type == GAL_INPUT_POINTER_MOVE) {
            ev.type = SDL_MOUSEMOTION;
            ev.motion.x = px;
            ev.motion.y = py;
        } else {
            ev.type = (event->type == GAL_INPUT_POINTER_DOWN) ? SDL_MOUSEBUTTONDOWN : SDL_MOUSEBUTTONUP;
            ev.button.button = (event->pointer_id == 2) ? SDL_BUTTON_RIGHT : SDL_BUTTON_LEFT;
            ev.button.state = (event->type == GAL_INPUT_POINTER_DOWN) ? SDL_PRESSED : SDL_RELEASED;
            ev.button.clicks = 1;
            ev.button.x = px;
            ev.button.y = py;
        }
        SDL_PushEvent(&ev);
        return GAL_OK;
    }
    case GAL_INPUT_KEY_DOWN:
    case GAL_INPUT_KEY_UP: {
        ev.type = (event->type == GAL_INPUT_KEY_DOWN) ? SDL_KEYDOWN : SDL_KEYUP;
        ev.key.state = (event->type == GAL_INPUT_KEY_DOWN) ? SDL_PRESSED : SDL_RELEASED;
        ev.key.keysym.sym = static_cast<SDL_Keycode>(event->key_code);
        ev.key.keysym.scancode = SDL_GetScancodeFromKey(ev.key.keysym.sym);
        SDL_PushEvent(&ev);
        return GAL_OK;
    }
    case GAL_INPUT_ACTION: {
        SDL_Keycode sym = SDLK_RETURN;
        bool pressOnly = true;
        switch (event->action) {
        case GAL_ACTION_CONFIRM: sym = SDLK_RETURN; break;
        case GAL_ACTION_CANCEL_MENU: sym = SDLK_ESCAPE; break;
        case GAL_ACTION_DPAD_UP: sym = SDLK_UP; break;
        case GAL_ACTION_DPAD_DOWN: sym = SDLK_DOWN; break;
        case GAL_ACTION_DPAD_LEFT: sym = SDLK_LEFT; break;
        case GAL_ACTION_DPAD_RIGHT: sym = SDLK_RIGHT; break;
        default: pressOnly = false; break;
        }
        if (pressOnly) {
            ev.type = SDL_KEYDOWN;
            ev.key.state = SDL_PRESSED;
            ev.key.keysym.sym = sym;
            ev.key.keysym.scancode = SDL_GetScancodeFromKey(sym);
            SDL_PushEvent(&ev);
            ev.type = SDL_KEYUP;
            ev.key.state = SDL_RELEASED;
            SDL_PushEvent(&ev);
        }
        return GAL_OK;
    }
    default:
        return GAL_OK;
    }
}

static gal_result_t mkxp_abi_get_video_surface(void *core_ctx, gal_video_surface_t *out_surface) {
    if (!core_ctx || !out_surface) return GAL_ERR_INVALID_ARG;
    if (gal_sdl_host_get_latest_frame(out_surface)) {
        return GAL_OK;
    }
    memset(out_surface, 0, sizeof(*out_surface));
    out_surface->backend = GAL_SURFACE_BACKEND_SOFTWARE_BUFFER;
    out_surface->pixel_format = GAL_PIXEL_FORMAT_RGBA8888;
    return GAL_OK;
}

static uint32_t mkxp_abi_audio_callback(void *core_ctx, float *out_pcm, uint32_t frames, uint32_t sr, uint32_t ch) {
    (void)core_ctx;
    return gal_sdl_host_pull_audio(out_pcm, frames, sr, ch);
}

static gal_result_t mkxp_abi_save_state(void *core_ctx, uint32_t slot, const char *state_path) {
    (void)core_ctx;
    (void)slot;
    (void)state_path;
    return GAL_ERR_UNSUPPORTED;
}

static gal_result_t mkxp_abi_load_state(void *core_ctx, uint32_t slot, const char *state_path) {
    (void)core_ctx;
    (void)slot;
    (void)state_path;
    return GAL_ERR_UNSUPPORTED;
}

static void mkxp_abi_notify_memory_pressure(void *core_ctx, gal_memory_pressure_t level) {
    auto *ctx = static_cast<GalMkxpContext *>(core_ctx);
    if (ctx && level == GAL_MEM_PRESSURE_CRITICAL) {
        mkxp_log(ctx, GAL_LOG_INFO, "Critical memory pressure reported to GalCoreMkxpZ");
    }
}

static void mkxp_abi_notify_jit_changed(void *core_ctx, bool avail, bool enabled, uint32_t limit_mb) {
    auto *ctx = static_cast<GalMkxpContext *>(core_ctx);
    if (!ctx) return;
    ctx->jitAvailable.store(avail);
    ctx->jitEnabled.store(enabled);
    if (limit_mb >= 16 && limit_mb <= 128) {
        ctx->jitCacheLimitMB.store(limit_mb);
    }
}

static void mkxp_abi_set_text_hook(void *core_ctx, bool enabled) {
    if (auto *ctx = static_cast<GalMkxpContext *>(core_ctx)) {
        ctx->textHookEnabled.store(enabled);
    }
}

static void mkxp_abi_set_encoding_override(void *core_ctx, const char *encoding_name) {
    (void)core_ctx;
    (void)encoding_name;
}

static const char *mkxp_abi_get_last_error(void *core_ctx) {
    auto *ctx = static_cast<GalMkxpContext *>(core_ctx);
    return ctx ? ctx->lastError.c_str() : "";
}

static void mkxp_abi_teardown(void *core_ctx) {
    auto *ctx = static_cast<GalMkxpContext *>(core_ctx);
    if (!ctx) return;

    if (ctx->workerStarted && ctx->workerThread.joinable()) {
        if (!ctx->finished.load()) {
            SDL_Event q{};
            q.type = SDL_QUIT;
            SDL_PushEvent(&q);
        }
        ctx->workerThread.join();
        ctx->workerStarted = false;
    }

    {
        std::lock_guard<std::mutex> lk(g_mkxp_active_mutex);
        if (g_active_mkxp_ctx == ctx) {
            g_active_mkxp_ctx = nullptr;
        }
    }

    gal_sdl_host_reset();
    delete ctx;
}

static const gal_core_vtable_t g_mkxpz_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.mkxp_z",
        "RPG Maker XP / VX / VX Ace (mkxp-z + Ruby 3.3 + ANGLE)",
        "2.4.2",
        "GPL-2.0-or-later",
        GAL_ENGINE_RPGMAKER_XP_VX_VXA,
        GAL_JIT_BACKEND_RUBY_YJIT,
        true,
        true
    },
    mkxp_abi_init,
    mkxp_abi_load_game,
    mkxp_abi_frame_step,
    mkxp_abi_send_input,
    mkxp_abi_get_video_surface,
    mkxp_abi_audio_callback,
    mkxp_abi_save_state,
    mkxp_abi_load_state,
    mkxp_abi_notify_memory_pressure,
    mkxp_abi_notify_jit_changed,
    mkxp_abi_set_text_hook,
    mkxp_abi_set_encoding_override,
    mkxp_abi_get_last_error,
    mkxp_abi_teardown
};

} // namespace

int gal_mkxpz_ruby_boot_if_needed(bool yjit_enabled, uint32_t yjit_cache_mb, std::string &err_out) {
    if (g_ruby_vm_booted) {
        if (!g_ruby_boot_ok) {
            err_out = g_ruby_boot_error;
            return -1;
        }
        return 0;
    }
    g_ruby_vm_booted = true;

    /* ruby_sysinit and RUBY_INIT_STACK already executed at the outer frame of ruby_executor_loop(). */
    ruby_init();

    std::string yjitSizeArg = "--yjit-exec-mem-size=" + std::to_string(yjit_cache_mb > 0 ? yjit_cache_mb : 32);
    std::vector<const char *> rubyArgs{"mkxp-z", "--disable-gems", "-e", ""};
    if (yjit_enabled) {
        rubyArgs.push_back("--yjit");
        rubyArgs.push_back(yjitSizeArg.c_str());
    }

    void *node = ruby_options(static_cast<int>(rubyArgs.size()), const_cast<char **>(rubyArgs.data()));
    int state = 0;
    bool valid = ruby_executable_node(node, &state);
    if (valid) {
        state = ruby_exec_node(node);
    }
    if (!valid || state != 0) {
        g_ruby_boot_ok = false;
        g_ruby_boot_error = "Ruby 3.3 initialization failed (ruby_exec_node error)";
        err_out = g_ruby_boot_error;
        return -1;
    }

    rb_enc_set_default_internal(rb_enc_from_encoding(rb_utf8_encoding()));
    rb_enc_set_default_external(rb_enc_from_encoding(rb_utf8_encoding()));
    g_ruby_boot_ok = true;
    return 0;
}

void gal_mkxpz_ruby_run_on_vm_thread(void (*fn)(void *), void *ud) {
    ensure_ruby_executor_started();
    RubyTask task{};
    task.fn = fn;
    task.ud = ud;
    {
        std::lock_guard<std::mutex> lk(g_ruby_q_mu);
        g_ruby_q.push(&task);
    }
    g_ruby_q_cv.notify_one();

    std::unique_lock<std::mutex> tlk(task.mu);
    task.cv.wait(tlk, [&] { return task.done; });
}

uint32_t gal_mkxpz_get_yjit_cache_mb(void) {
    std::lock_guard<std::mutex> lk(g_mkxp_active_mutex);
    return g_active_mkxp_ctx ? g_active_mkxp_ctx->jitCacheLimitMB.load() : 32u;
}

void gal_mkxpz_on_error(const char *msg) {
    if (!msg) return;
    std::lock_guard<std::mutex> lk(g_mkxp_active_mutex);
    if (g_active_mkxp_ctx) {
        g_active_mkxp_ctx->lastError = msg;
        mkxp_log(g_active_mkxp_ctx, GAL_LOG_ERROR, msg);
    }
}

void gal_mkxpz_on_text(const char *text) {
    if (!text || text[0] == '\0') return;
    std::lock_guard<std::mutex> lk(g_mkxp_active_mutex);
    if (!g_active_mkxp_ctx || !g_active_mkxp_ctx->textHookEnabled.load()) return;
    if (!g_active_mkxp_ctx->config.text_hook_cb) return;
    if (g_active_mkxp_ctx->lastText == text) return;
    g_active_mkxp_ctx->lastText = text;
    g_active_mkxp_ctx->config.text_hook_cb("", g_active_mkxp_ctx->lastText.c_str(), g_active_mkxp_ctx->config.host_userdata);
}

extern "C" GAL_API gal_result_t gal_core_mkxpz_register(void) {
    return gal_core_register_vtable(&g_mkxpz_vtable);
}
