#include "gal_core_abi.h"
#include "gal_native_cores.h"
#include "gal_sdl_host.h"

extern "C" {
#include "system4.h"
#include "system4/ini.h"
#include "system4/string.h"
#include "system4/utfsjis.h"
const char *gal_xsystem4_find_embedded_shader(const char *path, size_t *out_len);
int gal_xsystem4_main(int argc, char *argv[]);
}

#include <GLES3/gl3.h>
#define SDL_MAIN_HANDLED
#include <SDL2/SDL.h>

#include <atomic>
#include <cctype>
#include <cstdint>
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

namespace {

struct GalXSys4Context {
    gal_core_init_config_t config{};
    gal_game_launch_params_t params{};
    std::string rootDir;
    std::string saveDir;
    std::string cacheDir;
    std::string fontPath;
    std::string lastError;
    std::string lastDialogue;

    pthread_t thread{};
    bool threadStarted = false;
    std::atomic<bool> finished{false};
    std::atomic<bool> textHookEnabled{true};
    int exitCode = 0;
};

static std::mutex g_xsys4_active_mutex;
static GalXSys4Context *g_active_xsys4_ctx = nullptr;
static thread_local sigjmp_buf t_xsys4_exit_jmp;
static thread_local bool t_xsys4_exit_jmp_armed = false;

static bool file_exists(const std::string &path) {
    struct stat st{};
    return !path.empty() && ::stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

static bool dir_exists(const std::string &path) {
    struct stat st{};
    return !path.empty() && ::stat(path.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

static void xsys4_log(GalXSys4Context *ctx, gal_log_level_t lvl, const std::string &msg) {
    if (ctx && ctx->config.log_cb) {
        ctx->config.log_cb(lvl, "galnexus.xsystem4", msg.c_str(), ctx->config.host_userdata);
    }
}

static bool contains_icase(const char *haystack, const char *needle) {
    if (!haystack || !needle || needle[0] == '\0') return false;
    std::string h(haystack), n(needle);
    for (char &c : h) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    for (char &c : n) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return h.find(n) != std::string::npos;
}

static std::string resolve_xsys4_font(const gal_core_init_config_t &cfg, const gal_game_launch_params_t &params, const std::string &root) {
    if (params.custom_font_path && file_exists(params.custom_font_path)) {
        return params.custom_font_path;
    }
    const char *local[] = {"fonts/VL-Gothic-Regular.ttf", "fonts/HanaMinA.ttf", "default.ttf", "MTLc3m.ttf"};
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
        "/System/Library/Fonts/Core/HiraginoSansGB.ttc",
        "/System/Library/Fonts/Core/Helvetica.ttc"
    };
    for (const char *sysFont : iosFonts) {
        if (file_exists(sysFont)) return sysFont;
    }
    return "";
}

static GLuint compile_shader(GLenum type, const char *preamble, const char *body, std::string &errOut) {
    const GLchar *srcs[2] = {preamble, body};
    GLuint sh = glCreateShader(type);
    if (!sh) return 0;
    glShaderSource(sh, 2, srcs, nullptr);
    glCompileShader(sh);
    GLint ok = GL_FALSE;
    glGetShaderiv(sh, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char logBuf[512]{};
        glGetShaderInfoLog(sh, sizeof(logBuf) - 1, nullptr, logBuf);
        errOut = logBuf;
        glDeleteShader(sh);
        return 0;
    }
    return sh;
}

static bool run_xsys4_selftest(GalXSys4Context *ctx) {
    // 1. Verify libsys4 sjis2utf transcoding ("テスト" Shift-JIS -> UTF-8)
    const char sjis_bytes[] = {(char)0x83, (char)0x65, (char)0x83, (char)0x58, (char)0x83, (char)0x67, 0};
    char *utf_out = sjis2utf(sjis_bytes, 6);
    if (!utf_out || std::strcmp(utf_out, "\xE3\x83\x86\xE3\x82\xB9\xE3\x83\x88") != 0) {
        std::free(utf_out);
        ctx->lastError = "libsys4 sjis2utf selftest failed";
        return false;
    }
    std::free(utf_out);

    // 2. Verify Bison/Flex libsys4 System40.ini parser on a real temporary INI file
    std::string iniPath = ctx->cacheDir + "/System40.ini";
    if (FILE *fp = std::fopen(iniPath.c_str(), "wb")) {
        const char *iniBody =
            "GameName = \"GalNexusSys4Test\"\n"
            "CodeName = \"Test.ain\"\n"
            "ViewWidth = 800\n"
            "ViewHeight = 600\n";
        std::fwrite(iniBody, 1, std::strlen(iniBody), fp);
        std::fclose(fp);
    } else {
        ctx->lastError = "Failed to write temporary System40.ini for selftest";
        return false;
    }
    int nrEntries = 0;
    struct ini_entry *entries = ini_parse(iniPath.c_str(), &nrEntries);
    if (!entries || nrEntries < 4) {
        ctx->lastError = "libsys4 ini_parse failed on selftest System40.ini";
        return false;
    }
    int viewW = 0;
    for (int i = 0; i < nrEntries; ++i) {
        if (entries[i].name && std::strcmp(entries[i].name->text, "ViewWidth") == 0 && entries[i].value.type == INI_INTEGER) {
            viewW = entries[i].value.i;
        }
        ini_free_entry(&entries[i]);
    }
    std::free(entries);
    if (viewW != 800) {
        ctx->lastError = "libsys4 ini_parse ViewWidth mismatch";
        return false;
    }

    // 3. Verify embedded xsystem4 shader lookup + real ANGLE Metal GLES 3.0 rendering via SDL2 galnexus driver
    size_t vsLen = 0;
    size_t fsLen = 0;
    const char *vsBody = gal_xsystem4_find_embedded_shader("shaders/render.v.glsl", &vsLen);
    const char *fsBody = gal_xsystem4_find_embedded_shader("shaders/fill.f.glsl", &fsLen);
    if (!vsBody || !fsBody || vsLen == 0 || fsLen == 0) {
        ctx->lastError = "Embedded xsystem4 shaders missing";
        return false;
    }

    SDL_SetMainReady();
    SDL_SetHint(SDL_HINT_VIDEODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_AUDIODRIVER, "galnexus");
    if (SDL_Init(SDL_INIT_VIDEO) < 0) {
        ctx->lastError = std::string("SDL_Init(VIDEO) failed: ") + SDL_GetError();
        return false;
    }
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 3);
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 0);
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_ES);

    SDL_Window *win = SDL_CreateWindow(
        "XSystem4-Selftest",
        SDL_WINDOWPOS_UNDEFINED,
        SDL_WINDOWPOS_UNDEFINED,
        320,
        240,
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

    const char *preamble = "#version 300 es\nprecision highp float;\nprecision highp int;\n";
    std::string shErr;
    GLuint vs = compile_shader(GL_VERTEX_SHADER, preamble, vsBody, shErr);
    if (!vs) {
        ctx->lastError = "ANGLE Metal GLES3 vertex shader compile failed: " + shErr;
        SDL_GL_DeleteContext(glCtx);
        SDL_DestroyWindow(win);
        SDL_Quit();
        return false;
    }
    GLuint fs = compile_shader(GL_FRAGMENT_SHADER, preamble, fsBody, shErr);
    if (!fs) {
        ctx->lastError = "ANGLE Metal GLES3 fragment shader compile failed: " + shErr;
        glDeleteShader(vs);
        SDL_GL_DeleteContext(glCtx);
        SDL_DestroyWindow(win);
        SDL_Quit();
        return false;
    }
    GLuint prog = glCreateProgram();
    glAttachShader(prog, vs);
    glAttachShader(prog, fs);
    glLinkProgram(prog);
    GLint linked = GL_FALSE;
    glGetProgramiv(prog, GL_LINK_STATUS, &linked);
    if (!linked) {
        ctx->lastError = "ANGLE Metal GLES3 program link failed";
        glDeleteProgram(prog);
        glDeleteShader(vs);
        glDeleteShader(fs);
        SDL_GL_DeleteContext(glCtx);
        SDL_DestroyWindow(win);
        SDL_Quit();
        return false;
    }

    glViewport(0, 0, 320, 240);
    glClearColor(0.95f, 0.42f, 0.62f, 1.0f);
    glClear(GL_COLOR_BUFFER_BIT);
    SDL_GL_SwapWindow(win);

    glDeleteProgram(prog);
    glDeleteShader(vs);
    glDeleteShader(fs);
    SDL_GL_DeleteContext(glCtx);
    SDL_DestroyWindow(win);
    SDL_Quit();

    gal_video_surface_t surf{};
    if (!gal_sdl_host_get_latest_frame(&surf) || surf.width != 320 || surf.height != 240 || !surf.pixel_buffer) {
        ctx->lastError = "ANGLE Metal SwapWindow did not submit expected 320x240 frame";
        return false;
    }
    const auto *px = static_cast<const uint8_t *>(surf.pixel_buffer);
    if (px[0] < 180 || px[3] < 200) {
        ctx->lastError = "ANGLE Metal readback pixel color mismatch";
        return false;
    }

    if (ctx->textHookEnabled.load() && ctx->config.text_hook_cb) {
        ctx->config.text_hook_cb("", "XSystem4 ANGLE GLES3 Ready", ctx->config.host_userdata);
    }
    xsys4_log(ctx, GAL_LOG_INFO, "XSystem4 selftest passed (libsys4 + ANGLE Metal GLES3 shader pipeline)");
    return true;
}

static void *xsys4_thread_main(void *arg) {
    auto *ctx = static_cast<GalXSys4Context *>(arg);
    t_xsys4_exit_jmp_armed = true;

    int jumpStatus = sigsetjmp(t_xsys4_exit_jmp, 1);
    if (jumpStatus != 0) {
        ctx->exitCode = (jumpStatus == 999) ? 0 : jumpStatus;
        t_xsys4_exit_jmp_armed = false;
        SDL_Quit();
        ctx->finished.store(true);
        return nullptr;
    }

    SDL_SetMainReady();
    SDL_SetHint(SDL_HINT_VIDEODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_AUDIODRIVER, "galnexus");
    SDL_setenv("SDL_VIDEODRIVER", "galnexus", 1);
    SDL_setenv("SDL_AUDIODRIVER", "galnexus", 1);

    if (!ctx->saveDir.empty()) {
        ::setenv("XSYSTEM4_HOME", ctx->saveDir.c_str(), 1);
    }
    ::chdir(ctx->rootDir.c_str());

    std::vector<std::string> argvStorage;
    argvStorage.emplace_back("xsystem4");
    argvStorage.emplace_back("-e");
    argvStorage.emplace_back("--save-folder");
    argvStorage.push_back(ctx->saveDir);
    if (!ctx->fontPath.empty()) {
        argvStorage.emplace_back("--font-gothic");
        argvStorage.push_back(ctx->fontPath);
        argvStorage.emplace_back("--font-mincho");
        argvStorage.push_back(ctx->fontPath);
    }
    const char *encPtr = (ctx->params.encoding_override && ctx->params.encoding_override[0] != '\0')
        ? ctx->params.encoding_override
        : ctx->config.default_encoding;
    if (contains_icase(encPtr, "gbk") || contains_icase(encPtr, "gb18030")) {
        argvStorage.emplace_back("--encoding");
        argvStorage.emplace_back("gbk");
    }
    argvStorage.push_back(ctx->rootDir);

    std::vector<char *> argvPtrs;
    for (std::string &s : argvStorage) {
        argvPtrs.push_back(const_cast<char *>(s.c_str()));
    }
    argvPtrs.push_back(nullptr);

    gal_xsystem4_main(static_cast<int>(argvPtrs.size() - 1), argvPtrs.data());

    t_xsys4_exit_jmp_armed = false;
    SDL_Quit();
    ctx->finished.store(true);
    return nullptr;
}

static gal_result_t xsys4_abi_init(const gal_core_init_config_t *config, void **out_ctx) {
    if (!config || !out_ctx) return GAL_ERR_INVALID_ARG;
    if (config->abi_version != GAL_CORE_ABI_VERSION) return GAL_ERR_ABI_MISMATCH;

    auto *ctx = new GalXSys4Context();
    ctx->config = *config;
    ctx->saveDir = config->save_dir_path ? config->save_dir_path : "/tmp";
    ctx->cacheDir = config->cache_dir_path ? config->cache_dir_path : "/tmp";
    *out_ctx = ctx;
    xsys4_log(ctx, GAL_LOG_INFO, "Initialized GalCoreXSystem4 (xsystem4 + libsys4 + ANGLE Metal)");
    return GAL_OK;
}

static gal_result_t xsys4_abi_load_game(void *core_ctx, const gal_game_launch_params_t *params) {
    auto *ctx = static_cast<GalXSys4Context *>(core_ctx);
    if (!ctx || !params || !params->game_root_path) return GAL_ERR_INVALID_ARG;

    ctx->params = *params;
    ctx->rootDir = params->game_root_path;
    ctx->fontPath = resolve_xsys4_font(ctx->config, *params, ctx->rootDir);
    ctx->finished.store(false);
    gal_sdl_host_reset();

    if (ctx->rootDir == "__selftest__" ||
        (params->entry_file_path && std::strcmp(params->entry_file_path, "selftest") == 0)) {
        return run_xsys4_selftest(ctx) ? GAL_OK : GAL_ERR_GAME_LOAD_FAILED;
    }

    if (!dir_exists(ctx->rootDir)) {
        ctx->lastError = "System 4.x game directory not found: " + ctx->rootDir;
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    {
        std::lock_guard<std::mutex> lk(g_xsys4_active_mutex);
        if (g_active_xsys4_ctx && g_active_xsys4_ctx != ctx) {
            ctx->lastError = "Another AliceSoft System 4.x instance is still active";
            return GAL_ERR_ALREADY_INITIALIZED;
        }
        g_active_xsys4_ctx = ctx;
    }

    if (pthread_create(&ctx->thread, nullptr, xsys4_thread_main, ctx) != 0) {
        std::lock_guard<std::mutex> lk(g_xsys4_active_mutex);
        g_active_xsys4_ctx = nullptr;
        ctx->lastError = "Failed to spawn xsystem4 engine thread";
        return GAL_ERR_RUNTIME_FAULT;
    }
    ctx->threadStarted = true;
    return GAL_OK;
}

static gal_result_t xsys4_abi_frame_step(void *core_ctx, double delta_seconds) {
    (void)delta_seconds;
    auto *ctx = static_cast<GalXSys4Context *>(core_ctx);
    if (!ctx) return GAL_ERR_INVALID_ARG;
    SDL_PumpEvents();
    return GAL_OK;
}

static gal_result_t xsys4_abi_send_input(void *core_ctx, const gal_input_event_t *event) {
    auto *ctx = static_cast<GalXSys4Context *>(core_ctx);
    if (!ctx || !event) return GAL_ERR_INVALID_ARG;

    SDL_Event ev{};
    switch (event->type) {
    case GAL_INPUT_POINTER_DOWN:
    case GAL_INPUT_POINTER_MOVE:
    case GAL_INPUT_POINTER_UP: {
        int w = 800;
        int h = 600;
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
            ev.motion.state = (event->pointer_id == 2) ? SDL_BUTTON_RMASK : SDL_BUTTON_LMASK;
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
        bool pressOnly = false;
        switch (event->action) {
        case GAL_ACTION_CONFIRM: sym = SDLK_RETURN; pressOnly = true; break;
        case GAL_ACTION_CANCEL_MENU: sym = SDLK_ESCAPE; pressOnly = true; break;
        case GAL_ACTION_SKIP_HOLD_START:
            ev.type = SDL_KEYDOWN; ev.key.state = SDL_PRESSED;
            ev.key.keysym.sym = SDLK_LCTRL; ev.key.keysym.scancode = SDL_SCANCODE_LCTRL;
            SDL_PushEvent(&ev);
            return GAL_OK;
        case GAL_ACTION_SKIP_HOLD_END:
            ev.type = SDL_KEYUP; ev.key.state = SDL_RELEASED;
            ev.key.keysym.sym = SDLK_LCTRL; ev.key.keysym.scancode = SDL_SCANCODE_LCTRL;
            SDL_PushEvent(&ev);
            return GAL_OK;
        case GAL_ACTION_AUTO_TOGGLE: sym = SDLK_a; pressOnly = true; break;
        case GAL_ACTION_DPAD_UP: sym = SDLK_UP; pressOnly = true; break;
        case GAL_ACTION_DPAD_DOWN: sym = SDLK_DOWN; pressOnly = true; break;
        case GAL_ACTION_DPAD_LEFT: sym = SDLK_LEFT; pressOnly = true; break;
        case GAL_ACTION_DPAD_RIGHT: sym = SDLK_RIGHT; pressOnly = true; break;
        default: return GAL_OK;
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

static gal_result_t xsys4_abi_get_video_surface(void *core_ctx, gal_video_surface_t *out_surface) {
    if (!core_ctx || !out_surface) return GAL_ERR_INVALID_ARG;
    if (gal_sdl_host_get_latest_frame(out_surface)) {
        return GAL_OK;
    }
    memset(out_surface, 0, sizeof(*out_surface));
    out_surface->backend = GAL_SURFACE_BACKEND_SOFTWARE_BUFFER;
    out_surface->pixel_format = GAL_PIXEL_FORMAT_RGBA8888;
    return GAL_OK;
}

static uint32_t xsys4_abi_audio_callback(void *core_ctx, float *out_pcm, uint32_t frames, uint32_t sr, uint32_t ch) {
    (void)core_ctx;
    return gal_sdl_host_pull_audio(out_pcm, frames, sr, ch);
}

static gal_result_t xsys4_abi_save_state(void *core_ctx, uint32_t slot, const char *state_path) {
    (void)core_ctx;
    (void)slot;
    (void)state_path;
    return GAL_ERR_UNSUPPORTED;
}

static gal_result_t xsys4_abi_load_state(void *core_ctx, uint32_t slot, const char *state_path) {
    (void)core_ctx;
    (void)slot;
    (void)state_path;
    return GAL_ERR_UNSUPPORTED;
}

static void xsys4_abi_notify_memory_pressure(void *core_ctx, gal_memory_pressure_t level) {
    auto *ctx = static_cast<GalXSys4Context *>(core_ctx);
    if (ctx && level == GAL_MEM_PRESSURE_CRITICAL) {
        xsys4_log(ctx, GAL_LOG_INFO, "Received critical memory pressure in GalCoreXSystem4");
    }
}

static void xsys4_abi_set_text_hook(void *core_ctx, bool enabled) {
    if (auto *ctx = static_cast<GalXSys4Context *>(core_ctx)) {
        ctx->textHookEnabled.store(enabled);
    }
}

static void xsys4_abi_set_encoding_override(void *core_ctx, const char *encoding_name) {
    (void)core_ctx;
    if (contains_icase(encoding_name, "gbk") || contains_icase(encoding_name, "gb18030")) {
        use_gbk = true;
    } else if (contains_icase(encoding_name, "sjis") || contains_icase(encoding_name, "shift")) {
        use_gbk = false;
    }
}

static const char *xsys4_abi_get_last_error(void *core_ctx) {
    auto *ctx = static_cast<GalXSys4Context *>(core_ctx);
    return ctx ? ctx->lastError.c_str() : "";
}

static void xsys4_abi_teardown(void *core_ctx) {
    auto *ctx = static_cast<GalXSys4Context *>(core_ctx);
    if (!ctx) return;

    if (ctx->threadStarted && !ctx->finished.load()) {
        SDL_Event q{};
        q.type = SDL_QUIT;
        SDL_PushEvent(&q);
        for (int i = 0; i < 60 && !ctx->finished.load(); ++i) {
            usleep(10000);
        }
        pthread_join(ctx->thread, nullptr);
        ctx->threadStarted = false;
    } else if (ctx->threadStarted) {
        pthread_join(ctx->thread, nullptr);
        ctx->threadStarted = false;
    }

    {
        std::lock_guard<std::mutex> lk(g_xsys4_active_mutex);
        if (g_active_xsys4_ctx == ctx) {
            g_active_xsys4_ctx = nullptr;
        }
    }

    gal_sdl_host_reset();
    delete ctx;
}

static const gal_core_vtable_t g_xsys4_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.xsystem4",
        "AliceSoft System 4.x (xsystem4 + ANGLE Metal)",
        "1.0.0",
        "GPL-2.0-or-later",
        GAL_ENGINE_ALICESOFT_SYS4,
        GAL_JIT_BACKEND_NONE,
        false,
        true
    },
    xsys4_abi_init,
    xsys4_abi_load_game,
    xsys4_abi_frame_step,
    xsys4_abi_send_input,
    xsys4_abi_get_video_surface,
    xsys4_abi_audio_callback,
    xsys4_abi_save_state,
    xsys4_abi_load_state,
    xsys4_abi_notify_memory_pressure,
    nullptr,
    xsys4_abi_set_text_hook,
    xsys4_abi_set_encoding_override,
    xsys4_abi_get_last_error,
    xsys4_abi_teardown
};

} // namespace

extern "C" void gal_xsystem4_trap_exit(int code) {
    if (t_xsys4_exit_jmp_armed) {
        siglongjmp(t_xsys4_exit_jmp, code == 0 ? 999 : code);
    }
}

extern "C" void gal_xsystem4_on_dialogue(const char *utf8_text) {
    if (!utf8_text || utf8_text[0] == '\0') return;
    std::lock_guard<std::mutex> lk(g_xsys4_active_mutex);
    if (!g_active_xsys4_ctx || !g_active_xsys4_ctx->textHookEnabled.load()) return;
    if (!g_active_xsys4_ctx->config.text_hook_cb) return;
    if (g_active_xsys4_ctx->lastDialogue == utf8_text) return;
    g_active_xsys4_ctx->lastDialogue = utf8_text;
    g_active_xsys4_ctx->config.text_hook_cb(
        "",
        g_active_xsys4_ctx->lastDialogue.c_str(),
        g_active_xsys4_ctx->config.host_userdata
    );
}

extern "C" GAL_API gal_result_t gal_core_xsystem4_register(void) {
    return gal_core_register_vtable(&g_xsys4_vtable);
}
