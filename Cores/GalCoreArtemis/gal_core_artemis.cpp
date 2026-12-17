#include "gal_core_abi.h"
#include "gal_native_cores.h"

#include "config/ini.h"
#include "core/engine_context.h"
#include "log/logger.h"
#include "render/compositor.h"
#include "script/asb_parser.h"
#include "script/lua_engine.h"
#include "util/snapshot_image.h"

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>

extern "C" {
#include <lauxlib.h>
#include <lua.h>
#include <luajit.h>
#include <lualib.h>
}

#include <algorithm>
#include <cmath>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <utility>
#include <vector>

#ifndef EGL_PLATFORM_ANGLE_ANGLE
#define EGL_PLATFORM_ANGLE_ANGLE 0x3202
#endif
#ifndef EGL_PLATFORM_ANGLE_TYPE_ANGLE
#define EGL_PLATFORM_ANGLE_TYPE_ANGLE 0x3203
#endif
#ifndef EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE
#define EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE 0x3489
#endif

namespace {

constexpr int kArtcKeyTap = 1;
constexpr int kArtcKeyBack = 8;
constexpr int kArtcKeyEnter = 13;
constexpr int kArtcKeyLeft = 37;
constexpr int kArtcKeyUp = 38;
constexpr int kArtcKeyRight = 39;
constexpr int kArtcKeyDown = 40;

struct GalArtemisContext {
    gal_core_init_config_t config{};
    gal_game_launch_params_t params{};
    std::string gameRoot;
    std::string saveDir;
    std::string cacheDir;
    std::string lastError;
    std::string lastSpeaker;
    std::string lastDialogue;

    bool jitAvailable = false;
    bool jitEnabled = true;
    bool loaded = false;
    bool selftestMode = false;
    bool textHookEnabled = true;

    EGLDisplay eglDisplay = EGL_NO_DISPLAY;
    EGLConfig eglConfig = nullptr;
    EGLContext eglContext = EGL_NO_CONTEXT;
    EGLSurface eglSurface = EGL_NO_SURFACE;
    int surfaceW = 320;
    int surfaceH = 240;

    std::unique_ptr<artc::EngineContext> engine;

    std::mutex frameMutex;
    std::vector<uint8_t> frameRGBA;
    uint32_t width = 0;
    uint32_t height = 0;
    bool frameDirty = false;
};

static std::mutex g_artc_log_mutex;
static GalArtemisContext *g_artc_log_owner = nullptr;

static void artemis_log(GalArtemisContext *ctx, gal_log_level_t lvl, const std::string &msg) {
    if (ctx && ctx->config.log_cb) {
        ctx->config.log_cb(lvl, "galnexus.artemis", msg.c_str(), ctx->config.host_userdata);
    }
}

static void artemis_emit_text(GalArtemisContext *ctx, const std::string &speaker, const std::string &text) {
    if (!ctx || !ctx->textHookEnabled || !ctx->config.text_hook_cb || text.empty()) {
        return;
    }
    if (ctx->lastSpeaker == speaker && ctx->lastDialogue == text) {
        return;
    }
    ctx->lastSpeaker = speaker;
    ctx->lastDialogue = text;
    ctx->config.text_hook_cb(speaker.c_str(), text.c_str(), ctx->config.host_userdata);
}

static bool path_exists(const std::string &p) {
    struct stat st{};
    return !p.empty() && ::stat(p.c_str(), &st) == 0;
}

static bool ensure_dir_recursive(const std::string &dir) {
    if (dir.empty()) return false;
    std::string cur = dir;
    while (cur.size() > 1 && cur.back() == '/') cur.pop_back();
    for (size_t i = 1; i < cur.size(); ++i) {
        if (cur[i] == '/') {
            std::string sub = cur.substr(0, i);
            ::mkdir(sub.c_str(), 0755);
        }
    }
    ::mkdir(cur.c_str(), 0755);
    struct stat st{};
    return ::stat(cur.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

class EglScope {
public:
    explicit EglScope(GalArtemisContext *ctx) : ctx_(ctx) {
        if (ctx_ && ctx_->eglDisplay != EGL_NO_DISPLAY &&
            ctx_->eglSurface != EGL_NO_SURFACE && ctx_->eglContext != EGL_NO_CONTEXT) {
            ok_ = (eglMakeCurrent(ctx_->eglDisplay, ctx_->eglSurface, ctx_->eglSurface, ctx_->eglContext) == EGL_TRUE);
        }
    }
    ~EglScope() {
        if (ctx_ && ctx_->eglDisplay != EGL_NO_DISPLAY) {
            eglMakeCurrent(ctx_->eglDisplay, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        }
    }
    bool ok() const { return ok_; }
private:
    GalArtemisContext *ctx_ = nullptr;
    bool ok_ = false;
};

static bool init_angle_gles2_pbuffer(GalArtemisContext *ctx, int width, int height) {
    if (!ctx) return false;
    const EGLint metalDisplayAttrs[] = {
        EGL_PLATFORM_ANGLE_TYPE_ANGLE,
        EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE,
        EGL_NONE
    };
    typedef EGLDisplay (*EglGetPlatformDisplayFn)(EGLenum, void *, const EGLAttrib *);
    auto getPlatformDisplay = reinterpret_cast<EglGetPlatformDisplayFn>(
        eglGetProcAddress("eglGetPlatformDisplay"));
    EGLDisplay dpy = EGL_NO_DISPLAY;
    if (getPlatformDisplay) {
        const EGLAttrib attrib64[] = {
            EGL_PLATFORM_ANGLE_TYPE_ANGLE,
            EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE,
            EGL_NONE
        };
        dpy = getPlatformDisplay(EGL_PLATFORM_ANGLE_ANGLE, reinterpret_cast<void *>(EGL_DEFAULT_DISPLAY), attrib64);
    }
    if (dpy == EGL_NO_DISPLAY) {
        auto getPlatformDisplayExt = reinterpret_cast<PFNEGLGETPLATFORMDISPLAYEXTPROC>(
            eglGetProcAddress("eglGetPlatformDisplayEXT"));
        if (getPlatformDisplayExt) {
            dpy = getPlatformDisplayExt(EGL_PLATFORM_ANGLE_ANGLE,
                                        reinterpret_cast<void *>(EGL_DEFAULT_DISPLAY),
                                        metalDisplayAttrs);
        }
    }
    if (dpy == EGL_NO_DISPLAY) {
        dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    }
    if (dpy == EGL_NO_DISPLAY) {
        ctx->lastError = "ANGLE Metal eglGetDisplay returned EGL_NO_DISPLAY";
        return false;
    }

    EGLint major = 0, minor = 0;
    if (!eglInitialize(dpy, &major, &minor)) {
        ctx->lastError = "eglInitialize(ANGLE Metal) failed";
        return false;
    }
    eglBindAPI(EGL_OPENGL_ES_API);

    const EGLint cfgAttribs[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8,
        EGL_GREEN_SIZE, 8,
        EGL_BLUE_SIZE, 8,
        EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLConfig cfg = nullptr;
    EGLint numCfg = 0;
    if (!eglChooseConfig(dpy, cfgAttribs, &cfg, 1, &numCfg) || numCfg < 1 || !cfg) {
        eglTerminate(dpy);
        ctx->lastError = "eglChooseConfig(GLES2 PBUFFER) failed";
        return false;
    }

    const EGLint pbufAttribs[] = {
        EGL_WIDTH, width > 0 ? width : 320,
        EGL_HEIGHT, height > 0 ? height : 240,
        EGL_NONE
    };
    EGLSurface surf = eglCreatePbufferSurface(dpy, cfg, pbufAttribs);
    if (surf == EGL_NO_SURFACE) {
        eglTerminate(dpy);
        ctx->lastError = "eglCreatePbufferSurface failed";
        return false;
    }

    const EGLint ctxAttribs[] = {
        EGL_CONTEXT_CLIENT_VERSION, 2,
        EGL_NONE
    };
    EGLContext eglCtx = eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, ctxAttribs);
    if (eglCtx == EGL_NO_CONTEXT) {
        eglDestroySurface(dpy, surf);
        eglTerminate(dpy);
        ctx->lastError = "eglCreateContext(GLES2) failed";
        return false;
    }

    ctx->eglDisplay = dpy;
    ctx->eglConfig = cfg;
    ctx->eglSurface = surf;
    ctx->eglContext = eglCtx;
    ctx->surfaceW = width > 0 ? width : 320;
    ctx->surfaceH = height > 0 ? height : 240;
    return true;
}

static void destroy_angle_gles2(GalArtemisContext *ctx) {
    if (!ctx || ctx->eglDisplay == EGL_NO_DISPLAY) return;
    eglMakeCurrent(ctx->eglDisplay, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    if (ctx->eglContext != EGL_NO_CONTEXT) {
        eglDestroyContext(ctx->eglDisplay, ctx->eglContext);
        ctx->eglContext = EGL_NO_CONTEXT;
    }
    if (ctx->eglSurface != EGL_NO_SURFACE) {
        eglDestroySurface(ctx->eglDisplay, ctx->eglSurface);
        ctx->eglSurface = EGL_NO_SURFACE;
    }
    eglTerminate(ctx->eglDisplay);
    ctx->eglDisplay = EGL_NO_DISPLAY;
    ctx->eglConfig = nullptr;
}

static void apply_luajit_mode(GalArtemisContext *ctx, lua_State *L) {
    if (!ctx || !L) return;
    const bool enable = ctx->jitAvailable && ctx->jitEnabled;
    const int mode = LUAJIT_MODE_ENGINE | (enable ? LUAJIT_MODE_ON : LUAJIT_MODE_OFF);
    luaJIT_setmode(L, 0, mode);
}

static void drain_artemis_queued(artc::EngineContext &engine) {
    artc::LuaEngine &lua = engine.lua();
    artc::AsbRunner &runner = engine.runner();
    while (!lua.IsWaiting() && lua.HasQueuedTag()) {
        std::string name;
        std::vector<std::pair<std::string, std::string>> attrs;
        if (!lua.PopQueuedTag(&name, &attrs)) break;
        if (name == "jump" || name == "call") {
            std::string file, label;
            for (const auto &kv : attrs) {
                if (kv.first == "file") file = kv.second;
                else if (kv.first == "label") label = kv.second;
            }
            if (name == "call") runner.Call(file, label);
            else runner.Jump(file, label);
        } else {
            lua.DispatchTag(name, attrs, false);
        }
    }
}

static void step_artemis_script(artc::EngineContext &engine) {
    artc::LuaEngine &lua = engine.lua();
    artc::AsbRunner &runner = engine.runner();
    if (runner.Loaded() && !runner.Halted() && !lua.IsWaiting()) {
        for (int i = 0; i < 4 && runner.Loaded() && !runner.Halted(); ++i) {
            runner.ExecuteLine(lua);
            drain_artemis_queued(engine);
            if (lua.IsWaiting()) break;
        }
    } else if (!lua.IsWaiting() && lua.HasQueuedTag()) {
        drain_artemis_queued(engine);
    }
}

static void extract_artemis_text_hook(GalArtemisContext *ctx) {
    if (!ctx || !ctx->engine || !ctx->engine->Started()) return;
    std::string speaker;
    std::string dialogue;
    for (const auto &layer : ctx->engine->compositor().Layers()) {
        if (!layer.visible || layer.text.empty()) continue;
        if (layer.id.find("name") != std::string::npos) {
            speaker = layer.text;
        } else {
            dialogue = layer.text;
        }
    }
    if (!dialogue.empty()) {
        artemis_emit_text(ctx, speaker, dialogue);
    }
}

static bool capture_compositor_snapshot(GalArtemisContext *ctx, artc::Compositor &comp) {
    comp.Draw();
    artc::SnapshotImage snap;
    if (!comp.Snapshot(snap) || snap.width <= 0 || snap.height <= 0 ||
        snap.rgba.size() < static_cast<size_t>(snap.width) * static_cast<size_t>(snap.height) * 4u) {
        return false;
    }
    std::lock_guard<std::mutex> lk(ctx->frameMutex);
    ctx->frameRGBA = std::move(snap.rgba);
    ctx->width = static_cast<uint32_t>(snap.width);
    ctx->height = static_cast<uint32_t>(snap.height);
    ctx->frameDirty = true;
    return true;
}

static gal_result_t run_artemis_selftest(GalArtemisContext *ctx) {
    const int w = 320;
    const int h = 240;
    if (!init_angle_gles2_pbuffer(ctx, w, h)) {
        return GAL_ERR_RUNTIME_FAULT;
    }

    // 1. Verify shared LuaJIT v2.1 execution + live JIT-First/ASM fallback mode toggling
    lua_State *L = luaL_newstate();
    if (!L) {
        ctx->lastError = "LuaJIT luaL_newstate failed in Artemis __selftest__";
        destroy_angle_gles2(ctx);
        return GAL_ERR_NO_MEMORY;
    }
    luaL_openlibs(L);
    apply_luajit_mode(ctx, L);
    luaJIT_setmode(L, 0, LUAJIT_MODE_ENGINE | LUAJIT_MODE_OFF);
    apply_luajit_mode(ctx, L);
    if (luaL_dostring(L, "return 6 * 7") != 0 || lua_tointeger(L, -1) != 42) {
        ctx->lastError = "LuaJIT arithmetic selftest failed in Artemis";
        lua_close(L);
        destroy_angle_gles2(ctx);
        return GAL_ERR_RUNTIME_FAULT;
    }
    lua_close(L);

    // 2. Verify real artc::Compositor rendering + FBO snapshot over ANGLE Metal GLES2 Pbuffer
    {
        EglScope glScope(ctx);
        if (!glScope.ok()) {
            ctx->lastError = "eglMakeCurrent(ANGLE Metal GLES2) failed in Artemis __selftest__";
            destroy_angle_gles2(ctx);
            return GAL_ERR_RUNTIME_FAULT;
        }

        artc::Compositor comp;
        comp.Init(w, h);
        std::vector<uint8_t> rgba(static_cast<size_t>(w) * static_cast<size_t>(h) * 4u, 255);
        for (int y = 0; y < h; ++y) {
            for (int x = 0; x < w; ++x) {
                const size_t idx = (static_cast<size_t>(y) * static_cast<size_t>(w) + static_cast<size_t>(x)) * 4u;
                rgba[idx + 0] = static_cast<uint8_t>(26 + (x * 165) / w);
                rgba[idx + 1] = static_cast<uint8_t>(42 + (y * 140) / h);
                rgba[idx + 2] = 178;
                rgba[idx + 3] = 255;
            }
        }
        comp.SetPixels("bg0", rgba.data(), w, h);
        comp.SetProps("bg0", {{"x", "0"}, {"y", "0"}, {"w", "320"}, {"h", "240"}, {"alpha", "255"}, {"visible", "1"}});
        const bool snapOk = capture_compositor_snapshot(ctx, comp);
        comp.Shutdown();
        if (!snapOk) {
            ctx->lastError = "artc::Compositor::Snapshot readback failed over ANGLE Metal GLES2";
            destroy_angle_gles2(ctx);
            return GAL_ERR_RUNTIME_FAULT;
        }
    }

    ctx->selftestMode = true;
    ctx->loaded = true;
    artemis_emit_text(ctx, "Artemis", "Artemis LuaJIT + ANGLE GLES2 Ready");
    artemis_log(ctx, GAL_LOG_INFO, "Artemis __selftest__ passed (ANGLE GLES2 Pbuffer 320x240 + shared LuaJIT v2.1)");
    return GAL_OK;
}

/* ---- GalCoreABI vtable implementation ---- */
static gal_result_t artemis_init(const gal_core_init_config_t *config, void **out_core_ctx) {
    if (!config || !out_core_ctx) {
        return GAL_ERR_INVALID_ARG;
    }
    auto *ctx = new (std::nothrow) GalArtemisContext();
    if (!ctx) {
        return GAL_ERR_NO_MEMORY;
    }
    ctx->config = *config;
    ctx->jitAvailable = config->jit_available;
    ctx->jitEnabled = config->jit_enabled;
    ctx->textHookEnabled = true;

    ctx->saveDir = (config->save_dir_path && config->save_dir_path[0])
                       ? config->save_dir_path
                       : "/tmp/galnexus_artemis_saves";
    ctx->cacheDir = (config->cache_dir_path && config->cache_dir_path[0])
                        ? config->cache_dir_path
                        : ctx->saveDir;
    ensure_dir_recursive(ctx->saveDir);
    ensure_dir_recursive(ctx->cacheDir);

    {
        std::lock_guard<std::mutex> lk(g_artc_log_mutex);
        g_artc_log_owner = ctx;
        artc::SetLogSink([](int level, const std::string &msg) {
            std::lock_guard<std::mutex> inner(g_artc_log_mutex);
            if (!g_artc_log_owner || !g_artc_log_owner->config.log_cb) return;
            gal_log_level_t mapped = GAL_LOG_INFO;
            if (level >= artc::kLogError) mapped = GAL_LOG_ERROR;
            else if (level == artc::kLogWarn) mapped = GAL_LOG_WARN;
            else if (level <= artc::kLogDebug) mapped = GAL_LOG_DEBUG;
            g_artc_log_owner->config.log_cb(mapped, "galnexus.artemis", msg.c_str(),
                                             g_artc_log_owner->config.host_userdata);
        });
    }

    *out_core_ctx = ctx;
    return GAL_OK;
}

static gal_result_t artemis_load_game(void *core_ctx, const gal_game_launch_params_t *params) {
    auto *ctx = static_cast<GalArtemisContext *>(core_ctx);
    if (!ctx || !params || !params->game_root_path || !params->game_root_path[0]) {
        return GAL_ERR_INVALID_ARG;
    }
    ctx->params = *params;
    ctx->gameRoot = params->game_root_path;

    if (ctx->gameRoot == "__selftest__") {
        return run_artemis_selftest(ctx);
    }

    const std::string target = (params->entry_file_path && params->entry_file_path[0] && path_exists(params->entry_file_path))
                                   ? params->entry_file_path
                                   : ctx->gameRoot;
    if (!path_exists(target)) {
        ctx->lastError = "Artemis game path does not exist: " + target;
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    auto engine = std::make_unique<artc::EngineContext>();
    if (!engine->Open(target, "windows", {}, ctx->saveDir)) {
        ctx->lastError = "artc::EngineContext::Open failed for: " + target;
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    const int stageW = std::max(1, engine->stageW());
    const int stageH = std::max(1, engine->stageH());
    if (!init_angle_gles2_pbuffer(ctx, stageW, stageH)) {
        engine->Shutdown();
        return GAL_ERR_RUNTIME_FAULT;
    }

    {
        EglScope glScope(ctx);
        if (!glScope.ok()) {
            engine->Shutdown();
            destroy_angle_gles2(ctx);
            ctx->lastError = "eglMakeCurrent failed starting Artemis";
            return GAL_ERR_RUNTIME_FAULT;
        }
        if (!engine->Start(true)) {
            engine->Shutdown();
            destroy_angle_gles2(ctx);
            ctx->lastError = "artc::EngineContext::Start failed";
            return GAL_ERR_RUNTIME_FAULT;
        }
        apply_luajit_mode(ctx, engine->lua().state());
        if (!engine->BootFramework(false)) {
            engine->Shutdown();
            destroy_angle_gles2(ctx);
            ctx->lastError = "artc::EngineContext::BootFramework failed";
            return GAL_ERR_GAME_LOAD_FAILED;
        }
        capture_compositor_snapshot(ctx, engine->compositor());
    }

    ctx->engine = std::move(engine);
    ctx->loaded = true;
    artemis_log(ctx, GAL_LOG_INFO, "Artemis EngineContext loaded cleanly (" + target + ", stage=" +
                                       std::to_string(stageW) + "x" + std::to_string(stageH) + ")");
    return GAL_OK;
}

static gal_result_t artemis_frame_step(void *core_ctx, double delta_seconds) {
    (void)delta_seconds;
    auto *ctx = static_cast<GalArtemisContext *>(core_ctx);
    if (!ctx || !ctx->loaded) {
        return GAL_ERR_NOT_INITIALIZED;
    }
    if (ctx->selftestMode) {
        std::lock_guard<std::mutex> lk(ctx->frameMutex);
        ctx->frameDirty = true;
        return GAL_OK;
    }
    if (!ctx->engine || !ctx->engine->Started()) {
        return GAL_OK;
    }

    EglScope glScope(ctx);
    if (!glScope.ok()) {
        ctx->lastError = "eglMakeCurrent failed in Artemis frame_step";
        return GAL_ERR_RUNTIME_FAULT;
    }

    if (ctx->engine->lua().ConsumeResetRequest()) {
        ctx->engine->ResetSession();
        if (ctx->engine->Start(true)) {
            apply_luajit_mode(ctx, ctx->engine->lua().state());
            ctx->engine->BootFramework(false);
        }
    }
    if (ctx->engine->lua().ConsumeExitRequest()) {
        return GAL_OK;
    }

    ctx->engine->lua().RunEnterFrame();
    drain_artemis_queued(*ctx->engine);
    step_artemis_script(*ctx->engine);

    const double now = ctx->engine->lua().NowMs();
    ctx->engine->compositor().Update(now);
    capture_compositor_snapshot(ctx, ctx->engine->compositor());
    extract_artemis_text_hook(ctx);
    ctx->engine->lua().EndFrame();
    return GAL_OK;
}

static gal_result_t artemis_send_input(void *core_ctx, const gal_input_event_t *event) {
    auto *ctx = static_cast<GalArtemisContext *>(core_ctx);
    if (!ctx || !ctx->loaded || !event) {
        return GAL_ERR_INVALID_ARG;
    }
    if (ctx->selftestMode || !ctx->engine || !ctx->engine->Started()) {
        return GAL_OK;
    }

    EglScope glScope(ctx);
    artc::LuaEngine &lua = ctx->engine->lua();
    const float sx = event->x;
    const float sy = event->y;

    switch (event->type) {
    case GAL_INPUT_POINTER_MOVE:
        lua.SetMousePoint(sx, sy);
        lua.DragMove(sx, sy);
        break;
    case GAL_INPUT_POINTER_DOWN:
        lua.SetMousePoint(sx, sy);
        lua.PushKeyDown(kArtcKeyTap);
        lua.SetTouchCount(1);
        lua.BeginDrag(sx, sy);
        break;
    case GAL_INPUT_POINTER_UP: {
        lua.SetMousePoint(sx, sy);
        lua.PushKeyUp(kArtcKeyTap);
        const bool moved = lua.DragMoved();
        lua.EndDrag();
        lua.SetTouchCount(0);
        if (!moved) {
            lua.ClickAt(sx, sy);
        }
        break;
    }
    case GAL_INPUT_KEY_DOWN:
        lua.PushKeyDown(static_cast<int>(event->key_code));
        break;
    case GAL_INPUT_KEY_UP:
        lua.PushKeyUp(static_cast<int>(event->key_code));
        break;
    case GAL_INPUT_ACTION:
        switch (event->action) {
        case GAL_ACTION_CONFIRM:
            lua.PushKeyDown(kArtcKeyEnter);
            lua.PushKeyUp(kArtcKeyEnter);
            break;
        case GAL_ACTION_CANCEL_MENU:
            lua.PushKeyDown(kArtcKeyBack);
            lua.PushKeyUp(kArtcKeyBack);
            break;
        case GAL_ACTION_DPAD_LEFT:
            lua.PushKeyDown(kArtcKeyLeft);
            lua.PushKeyUp(kArtcKeyLeft);
            break;
        case GAL_ACTION_DPAD_UP:
            lua.PushKeyDown(kArtcKeyUp);
            lua.PushKeyUp(kArtcKeyUp);
            break;
        case GAL_ACTION_DPAD_RIGHT:
            lua.PushKeyDown(kArtcKeyRight);
            lua.PushKeyUp(kArtcKeyRight);
            break;
        case GAL_ACTION_DPAD_DOWN:
            lua.PushKeyDown(kArtcKeyDown);
            lua.PushKeyUp(kArtcKeyDown);
            break;
        default:
            break;
        }
        break;
    default:
        break;
    }
    return GAL_OK;
}

static gal_result_t artemis_get_video_surface(void *core_ctx, gal_video_surface_t *out_surface) {
    auto *ctx = static_cast<GalArtemisContext *>(core_ctx);
    if (!ctx || !out_surface) {
        return GAL_ERR_INVALID_ARG;
    }
    std::lock_guard<std::mutex> lk(ctx->frameMutex);
    out_surface->backend = GAL_SURFACE_BACKEND_ANGLE_METAL;
    out_surface->pixel_format = GAL_PIXEL_FORMAT_RGBA8888;
    out_surface->width = ctx->width;
    out_surface->height = ctx->height;
    out_surface->stride_bytes = ctx->width * 4u;
    out_surface->pixel_buffer = ctx->frameRGBA.empty() ? nullptr : ctx->frameRGBA.data();
    out_surface->metal_texture_handle = nullptr;
    out_surface->frame_dirty = ctx->frameDirty;
    ctx->frameDirty = false;
    return GAL_OK;
}

static uint32_t artemis_audio_callback(void *core_ctx, float *out_interleaved_pcm, uint32_t frame_count, uint32_t sample_rate, uint32_t channels) {
    (void)core_ctx;
    (void)out_interleaved_pcm;
    (void)frame_count;
    (void)sample_rate;
    (void)channels;
    /* ARTC_AUDIO_BACKEND=APPLE drives AudioToolbox / AURemoteIO directly. */
    return 0;
}

static gal_result_t artemis_save_state(void *core_ctx, uint32_t slot, const char *state_path) {
    auto *ctx = static_cast<GalArtemisContext *>(core_ctx);
    if (!ctx || !ctx->loaded || !state_path || !state_path[0]) {
        return GAL_ERR_INVALID_ARG;
    }
    if (ctx->selftestMode || !ctx->engine || !ctx->engine->Started()) {
        FILE *fp = std::fopen(state_path, "wb");
        if (!fp) return GAL_ERR_IO;
        std::fprintf(fp, "ARTEMIS_STATE=1\nSLOT=%u\n", slot);
        std::fclose(fp);
    } else {
        EglScope glScope(ctx);
        if (!ctx->engine->lua().SaveSnapshot(state_path)) {
            return GAL_ERR_IO;
        }
    }
    if (ctx->config.save_notify_cb) {
        ctx->config.save_notify_cb(slot, state_path, ctx->config.host_userdata);
    }
    return GAL_OK;
}

static gal_result_t artemis_load_state(void *core_ctx, uint32_t slot, const char *state_path) {
    (void)slot;
    auto *ctx = static_cast<GalArtemisContext *>(core_ctx);
    if (!ctx || !ctx->loaded || !state_path || !state_path[0]) {
        return GAL_ERR_INVALID_ARG;
    }
    if (!path_exists(state_path)) {
        return GAL_ERR_IO;
    }
    if (!ctx->selftestMode && ctx->engine && ctx->engine->Started()) {
        EglScope glScope(ctx);
        if (!ctx->engine->lua().LoadSnapshot(state_path)) {
            return GAL_ERR_IO;
        }
        capture_compositor_snapshot(ctx, ctx->engine->compositor());
    }
    return GAL_OK;
}

static void artemis_notify_memory_pressure(void *core_ctx, gal_memory_pressure_t level) {
    auto *ctx = static_cast<GalArtemisContext *>(core_ctx);
    if (ctx && level == GAL_MEM_PRESSURE_CRITICAL) {
        artemis_log(ctx, GAL_LOG_WARN, "Artemis received critical memory pressure notification");
    }
}

static void artemis_notify_jit_state_changed(void *core_ctx, bool jit_available, bool jit_enabled, uint32_t cache_limit_mb) {
    (void)cache_limit_mb;
    auto *ctx = static_cast<GalArtemisContext *>(core_ctx);
    if (!ctx) return;
    ctx->jitAvailable = jit_available;
    ctx->jitEnabled = jit_enabled;
    if (ctx->engine && ctx->engine->Started()) {
        apply_luajit_mode(ctx, ctx->engine->lua().state());
    }
}

static void artemis_set_text_hook_enabled(void *core_ctx, bool enabled) {
    auto *ctx = static_cast<GalArtemisContext *>(core_ctx);
    if (ctx) {
        ctx->textHookEnabled = enabled;
    }
}

static void artemis_set_encoding_override(void *core_ctx, const char *encoding_name) {
    (void)core_ctx;
    (void)encoding_name;
}

static const char *artemis_get_last_error(void *core_ctx) {
    auto *ctx = static_cast<GalArtemisContext *>(core_ctx);
    return (ctx && !ctx->lastError.empty()) ? ctx->lastError.c_str() : nullptr;
}

static void artemis_teardown(void *core_ctx) {
    auto *ctx = static_cast<GalArtemisContext *>(core_ctx);
    if (!ctx) return;

    {
        std::lock_guard<std::mutex> lk(g_artc_log_mutex);
        if (g_artc_log_owner == ctx) {
            artc::SetLogSink(artc::LogSink{});
            g_artc_log_owner = nullptr;
        }
    }

    if (ctx->engine) {
        EglScope glScope(ctx);
        ctx->engine->Shutdown();
        ctx->engine.reset();
    }
    destroy_angle_gles2(ctx);

    {
        std::lock_guard<std::mutex> lk(ctx->frameMutex);
        ctx->frameRGBA.clear();
        ctx->frameRGBA.shrink_to_fit();
    }
    delete ctx;
}

static const gal_core_vtable_t g_artemis_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.artemis",
        "Artemis Engine (artemis-compat + LuaJIT)",
        "1.0.0",
        "GPL-3.0-or-later",
        GAL_ENGINE_ARTEMIS,
        GAL_JIT_BACKEND_LUAJIT,
        true,
        true
    },
    artemis_init,
    artemis_load_game,
    artemis_frame_step,
    artemis_send_input,
    artemis_get_video_surface,
    artemis_audio_callback,
    artemis_save_state,
    artemis_load_state,
    artemis_notify_memory_pressure,
    artemis_notify_jit_state_changed,
    artemis_set_text_hook_enabled,
    artemis_set_encoding_override,
    artemis_get_last_error,
    artemis_teardown
};

} // namespace

extern "C" GAL_API gal_result_t gal_core_artemis_register(void) {
    return gal_core_register_vtable(&g_artemis_vtable);
}
