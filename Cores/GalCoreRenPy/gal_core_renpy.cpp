#include "gal_core_abi.h"
#include "gal_encoding.h"
#include "gal_native_cores.h"
#include "gal_sdl_host.h"

#include <Python.h>
#include <SDL.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <malloc/malloc.h>
#include <mutex>
#include <string>
#include <sys/stat.h>
#include <thread>

extern "C" void gal_renpy_register_static_inittab(void);

namespace {

static std::mutex g_python_vm_mutex;
static std::atomic<bool> g_python_initialized{false};
static PyThreadState *g_main_thread_state = nullptr;

struct RenPyCoreState {
    gal_core_init_config_t config{};
    std::string gamePath;
    std::string saveDir;
    std::string cacheDir;
    std::string fontDir;
    std::string customFontPath;
    std::string encodingOverride;
    std::string lastError;

    std::atomic<bool> running{false};
    std::atomic<bool> workerFinished{false};
    std::atomic<bool> quitRequested{false};
    std::atomic<bool> textHookEnabled{true};
    std::atomic<int> pendingMemoryPressure{0};
    std::atomic<int> pendingSaveSlot{-1};
    std::atomic<int> pendingLoadSlot{-1};
    std::atomic<bool> jitAvailable{false};
    std::atomic<bool> jitEnabled{false};
    std::atomic<uint32_t> jitCacheLimitMB{32};
    std::atomic<uint32_t> textureLimitMB{384};
    std::atomic<uint32_t> viewportWidth{1280};
    std::atomic<uint32_t> viewportHeight{720};

    std::thread workerThread;
};

static std::mutex g_active_state_mutex;
static RenPyCoreState *g_active_state = nullptr;

static void renpy_log(RenPyCoreState *state, gal_log_level_t level, const std::string &msg) {
    if (state && state->config.log_cb) {
        state->config.log_cb(level, "galnexus.renpy", msg.c_str(), state->config.host_userdata);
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

static bool contains_icase(const char *haystack, const char *needle) {
    if (!haystack || !needle || needle[0] == '\0') return false;
    std::string h(haystack);
    std::string n(needle);
    for (char &c : h) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    for (char &c : n) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return h.find(n) != std::string::npos;
}

/* ==== Built-in Python bridge module: _galnexus_renpy ==== */

static PyObject *py_gal_log(PyObject *, PyObject *args) {
    int level = 1;
    const char *msg = nullptr;
    if (!PyArg_ParseTuple(args, "is", &level, &msg)) {
        return nullptr;
    }
    std::lock_guard<std::mutex> lk(g_active_state_mutex);
    if (g_active_state && msg) {
        gal_log_level_t lvl = GAL_LOG_INFO;
        if (level <= 0) lvl = GAL_LOG_DEBUG;
        else if (level == 2) lvl = GAL_LOG_WARN;
        else if (level >= 3) lvl = GAL_LOG_ERROR;
        renpy_log(g_active_state, lvl, msg);
    }
    Py_RETURN_NONE;
}

static PyObject *py_gal_publish_text(PyObject *, PyObject *args) {
    const char *speaker = "";
    const char *text = "";
    if (!PyArg_ParseTuple(args, "ss", &speaker, &text)) {
        return nullptr;
    }
    std::lock_guard<std::mutex> lk(g_active_state_mutex);
    if (g_active_state &&
        g_active_state->textHookEnabled.load() &&
        g_active_state->config.text_hook_cb &&
        text && text[0] != '\0') {
        g_active_state->config.text_hook_cb(
            speaker ? speaker : "",
            text,
            g_active_state->config.host_userdata
        );
    }
    Py_RETURN_NONE;
}

static PyObject *py_gal_poll_signals(PyObject *, PyObject *) {
    int mem = 0;
    int save_slot = -1;
    int load_slot = -1;
    bool quit = false;
    {
        std::lock_guard<std::mutex> lk(g_active_state_mutex);
        if (g_active_state) {
            mem = g_active_state->pendingMemoryPressure.exchange(0);
            save_slot = g_active_state->pendingSaveSlot.exchange(-1);
            load_slot = g_active_state->pendingLoadSlot.exchange(-1);
            quit = g_active_state->quitRequested.load();
        }
    }
    PyObject *dict = PyDict_New();
    if (!dict) return nullptr;
    PyObject *v_mem = PyLong_FromLong(mem);
    PyObject *v_save = PyLong_FromLong(save_slot);
    PyObject *v_load = PyLong_FromLong(load_slot);
    PyObject *v_quit = PyBool_FromLong(quit ? 1 : 0);
    PyDict_SetItemString(dict, "memory_pressure", v_mem);
    PyDict_SetItemString(dict, "save_slot", v_save);
    PyDict_SetItemString(dict, "load_slot", v_load);
    PyDict_SetItemString(dict, "quit_requested", v_quit);
    Py_DECREF(v_mem);
    Py_DECREF(v_save);
    Py_DECREF(v_load);
    Py_DECREF(v_quit);
    return dict;
}

static PyObject *py_gal_notify_save(PyObject *, PyObject *args) {
    int slot = 0;
    if (!PyArg_ParseTuple(args, "i", &slot)) {
        return nullptr;
    }
    std::lock_guard<std::mutex> lk(g_active_state_mutex);
    if (g_active_state && g_active_state->config.save_notify_cb && slot >= 0) {
        g_active_state->config.save_notify_cb(
            static_cast<uint32_t>(slot),
            g_active_state->saveDir.c_str(),
            g_active_state->config.host_userdata
        );
    }
    Py_RETURN_NONE;
}

static PyObject *py_gal_is_jit_enabled(PyObject *, PyObject *) {
    std::lock_guard<std::mutex> lk(g_active_state_mutex);
    bool en = g_active_state && g_active_state->jitAvailable.load() && g_active_state->jitEnabled.load();
    return PyBool_FromLong(en ? 1 : 0);
}

static PyMethodDef g_galnexus_renpy_methods[] = {
    {"log", py_gal_log, METH_VARARGS, "Forward message to GalCoreABI log callback."},
    {"publish_text", py_gal_publish_text, METH_VARARGS, "Emit Ren'Py dialogue text hook."},
    {"poll_signals", py_gal_poll_signals, METH_NOARGS, "Poll pending host signals."},
    {"notify_save", py_gal_notify_save, METH_VARARGS, "Notify host of save slot completion."},
    {"is_jit_enabled", py_gal_is_jit_enabled, METH_NOARGS, "Return host JIT activation state."},
    {nullptr, nullptr, 0, nullptr}
};

static struct PyModuleDef g_galnexus_renpy_module = {
    PyModuleDef_HEAD_INIT,
    "_galnexus_renpy",
    "GalNexus host bridge for Ren'Py 8 embedded CPython",
    -1,
    g_galnexus_renpy_methods
};

static PyObject *PyInit__galnexus_renpy(void) {
    return PyModule_Create(&g_galnexus_renpy_module);
}

static std::string resolve_runtime_zip_path(const RenPyCoreState *state) {
    const char *env = ::getenv("GALNEXUS_RENPY_RUNTIME_ZIP");
    if (env && file_exists(env)) {
        return std::string(env);
    }
    if (state && !state->cacheDir.empty()) {
        std::string p = state->cacheDir + "/renpy_runtime.zip";
        if (file_exists(p)) return p;
    }
    return "";
}

static gal_result_t ensure_python_vm_initialized(RenPyCoreState *state) {
    std::lock_guard<std::mutex> lk(g_python_vm_mutex);
    if (g_python_initialized.load() && Py_IsInitialized()) {
        return GAL_OK;
    }

    const std::string zip_path = resolve_runtime_zip_path(state);
    if (zip_path.empty()) {
        state->lastError = "Missing renpy_runtime.zip (GALNEXUS_RENPY_RUNTIME_ZIP not set)";
        renpy_log(state, GAL_LOG_ERROR, state->lastError);
        return GAL_ERR_NOT_INITIALIZED;
    }

    if (state && state->jitAvailable.load() && state->jitEnabled.load()) {
        ::setenv("PYTHON_JIT", "1", 1);
    } else {
        ::setenv("PYTHON_JIT", "0", 1);
    }

    gal_renpy_register_static_inittab();
    if (PyImport_AppendInittab("_galnexus_renpy", PyInit__galnexus_renpy) != 0) {
        state->lastError = "Failed to register _galnexus_renpy built-in module";
        renpy_log(state, GAL_LOG_ERROR, state->lastError);
        return GAL_ERR_RUNTIME_FAULT;
    }

    PyConfig py_cfg;
    PyConfig_InitIsolatedConfig(&py_cfg);
    py_cfg.install_signal_handlers = 0;
    py_cfg.site_import = 0;
    py_cfg.write_bytecode = 0;
    py_cfg.module_search_paths_set = 1;

    PyStatus st = PyConfig_SetBytesString(&py_cfg, &py_cfg.program_name, "GalNexusRenPy");
    if (PyStatus_Exception(st)) {
        state->lastError = st.err_msg ? st.err_msg : "PyConfig_SetBytesString failed";
        PyConfig_Clear(&py_cfg);
        return GAL_ERR_RUNTIME_FAULT;
    }

    wchar_t *w_zip = Py_DecodeLocale(zip_path.c_str(), nullptr);
    if (w_zip) {
        st = PyWideStringList_Append(&py_cfg.module_search_paths, w_zip);
        PyMem_RawFree(w_zip);
        if (PyStatus_Exception(st)) {
            state->lastError = st.err_msg ? st.err_msg : "PyWideStringList_Append failed";
            PyConfig_Clear(&py_cfg);
            return GAL_ERR_RUNTIME_FAULT;
        }
    }

    st = Py_InitializeFromConfig(&py_cfg);
    PyConfig_Clear(&py_cfg);
    if (PyStatus_Exception(st)) {
        state->lastError = st.err_msg ? st.err_msg : "Py_InitializeFromConfig failed";
        renpy_log(state, GAL_LOG_ERROR, state->lastError);
        return GAL_ERR_RUNTIME_FAULT;
    }

    /* Release main thread GIL so worker and teardown threads acquire it safely via PyGILState_Ensure(). */
    g_main_thread_state = PyEval_SaveThread();
    (void)g_main_thread_state;
    g_python_initialized.store(true);
    return GAL_OK;
}

static PyObject *build_py_config_dict(const RenPyCoreState *state, bool force_py2) {
    PyObject *d = PyDict_New();
    if (!d) return nullptr;
    auto put_str = [&](const char *k, const std::string &v) {
        PyObject *sv = PyUnicode_FromString(v.c_str());
        if (sv) {
            PyDict_SetItemString(d, k, sv);
            Py_DECREF(sv);
        }
    };
    auto put_int = [&](const char *k, long v) {
        PyObject *iv = PyLong_FromLong(v);
        if (iv) {
            PyDict_SetItemString(d, k, iv);
            Py_DECREF(iv);
        }
    };
    auto put_bool = [&](const char *k, bool v) {
        PyObject *bv = PyBool_FromLong(v ? 1 : 0);
        if (bv) {
            PyDict_SetItemString(d, k, bv);
            Py_DECREF(bv);
        }
    };

    put_str("game_path", state->gamePath);
    put_str("save_dir_path", state->saveDir);
    put_str("cache_dir_path", state->cacheDir);
    put_str("font_dir_path", state->fontDir);
    put_str("custom_font_path", state->customFontPath);
    put_str("encoding_override", state->encodingOverride);
    put_int("texture_cache_limit_mb", static_cast<long>(state->textureLimitMB.load()));
    put_int("jit_code_cache_limit_mb", static_cast<long>(state->jitCacheLimitMB.load()));
    put_bool("jit_enabled", state->jitAvailable.load() && state->jitEnabled.load());
    put_bool("force_py2", force_py2);
    return d;
}

static void log_python_exception(RenPyCoreState *state, const char *ctx) {
    PyObject *ptype = nullptr;
    PyObject *pvalue = nullptr;
    PyObject *ptraceback = nullptr;
    PyErr_Fetch(&ptype, &pvalue, &ptraceback);
    PyErr_NormalizeException(&ptype, &pvalue, &ptraceback);

    std::string detail = ctx ? std::string(ctx) + ": " : "";
    if (pvalue) {
        detail += Py_TYPE(pvalue)->tp_name ? std::string(Py_TYPE(pvalue)->tp_name) + ": " : "";
        PyObject *str_obj = PyObject_Str(pvalue);
        if (str_obj) {
            const char *utf8 = PyUnicode_AsUTF8(str_obj);
            if (utf8) detail += utf8;
            Py_DECREF(str_obj);
        }
        PyObject *tb_mod = PyImport_ImportModule("traceback");
        if (tb_mod) {
            PyObject *fmt_fn = PyObject_GetAttrString(tb_mod, "format_exception");
            if (fmt_fn && PyCallable_Check(fmt_fn)) {
                PyObject *exc_list = PyObject_CallFunctionObjArgs(
                    fmt_fn,
                    ptype ? ptype : Py_None,
                    pvalue,
                    ptraceback ? ptraceback : Py_None,
                    nullptr
                );
                if (exc_list && PyList_Check(exc_list)) {
                    PyObject *sep = PyUnicode_FromString("");
                    PyObject *joined = sep ? PyUnicode_Join(sep, exc_list) : nullptr;
                    if (joined) {
                        const char *tb_utf8 = PyUnicode_AsUTF8(joined);
                        if (tb_utf8 && tb_utf8[0] != '\0') {
                            detail += " | ";
                            detail += tb_utf8;
                        }
                        Py_DECREF(joined);
                    }
                    Py_XDECREF(sep);
                }
                Py_XDECREF(exc_list);
            }
            Py_XDECREF(fmt_fn);
            Py_DECREF(tb_mod);
        }
    } else {
        detail += "Unknown Python error";
    }
    PyErr_Clear();
    Py_XDECREF(ptype);
    Py_XDECREF(pvalue);
    Py_XDECREF(ptraceback);
    if (state) {
        state->lastError = detail;
    }
    renpy_log(state, GAL_LOG_ERROR, detail);
}

static gal_result_t run_python_selftest(RenPyCoreState *state, bool force_py2) {
    PyGILState_STATE gil = PyGILState_Ensure();
    gal_result_t res = GAL_OK;

    PyObject *boot = PyImport_ImportModule("gal_renpy_bootstrap");
    if (!boot) {
        log_python_exception(state, "Import gal_renpy_bootstrap failed");
        PyGILState_Release(gil);
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    PyObject *fn = PyObject_GetAttrString(boot, "run_selftest");
    PyObject *cfg = build_py_config_dict(state, force_py2);
    if (!fn || !cfg) {
        Py_XDECREF(fn);
        Py_XDECREF(cfg);
        Py_DECREF(boot);
        log_python_exception(state, "Missing run_selftest");
        PyGILState_Release(gil);
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    PyObject *rv = PyObject_CallFunctionObjArgs(fn, cfg, nullptr);
    if (!rv) {
        log_python_exception(state, "run_selftest raised exception");
        res = GAL_ERR_GAME_LOAD_FAILED;
    } else {
        PyObject *repr = PyObject_Repr(rv);
        if (repr) {
            const char *s = PyUnicode_AsUTF8(repr);
            if (s) renpy_log(state, GAL_LOG_INFO, std::string("Selftest OK: ") + s);
            Py_DECREF(repr);
        }
        Py_DECREF(rv);
    }

    Py_DECREF(cfg);
    Py_DECREF(fn);
    Py_DECREF(boot);
    PyGILState_Release(gil);
    return res;
}

static void run_renpy_worker(RenPyCoreState *state, bool force_py2) {
    state->running.store(true);
    state->workerFinished.store(false);
    PyGILState_STATE gil = PyGILState_Ensure();

    PyObject *boot = PyImport_ImportModule("gal_renpy_bootstrap");
    if (!boot) {
        log_python_exception(state, "Import gal_renpy_bootstrap failed");
    } else {
        PyObject *fn = PyObject_GetAttrString(boot, "launch_game");
        PyObject *cfg = build_py_config_dict(state, force_py2);
        if (fn && cfg) {
            PyObject *rv = PyObject_CallFunctionObjArgs(fn, cfg, nullptr);
            if (!rv) {
                log_python_exception(state, "launch_game terminated with error");
            } else {
                Py_DECREF(rv);
            }
        } else {
            log_python_exception(state, "Missing launch_game entry");
        }
        Py_XDECREF(cfg);
        Py_XDECREF(fn);
        Py_DECREF(boot);
    }

    PyGILState_Release(gil);
    state->running.store(false);
    state->workerFinished.store(true);
}

/* ==== GalCoreABI C99 vtable implementation ==== */

static gal_result_t core_init(const gal_core_init_config_t *config, void **out_ctx) {
    if (!config || !out_ctx) return GAL_ERR_INVALID_ARG;
    if (config->abi_version != GAL_CORE_ABI_VERSION) return GAL_ERR_ABI_MISMATCH;

    auto *state = new RenPyCoreState();
    state->config = *config;
    state->saveDir = config->save_dir_path ? config->save_dir_path : "/tmp";
    state->cacheDir = config->cache_dir_path ? config->cache_dir_path : "/tmp";
    state->fontDir = config->font_dir_path ? config->font_dir_path : "";
    state->encodingOverride = config->default_encoding ? config->default_encoding : "auto";
    state->jitAvailable.store(config->jit_available);
    state->jitEnabled.store(config->jit_enabled);
    state->jitCacheLimitMB.store(config->jit_code_cache_limit_mb > 0 ? config->jit_code_cache_limit_mb : 32);
    state->textureLimitMB.store(config->texture_cache_limit_mb > 0 ? config->texture_cache_limit_mb : 384);

    {
        std::lock_guard<std::mutex> lk(g_active_state_mutex);
        if (g_active_state != nullptr && g_active_state != state) {
            delete state;
            return GAL_ERR_ALREADY_INITIALIZED;
        }
        g_active_state = state;
    }

    gal_sdl_host_reset();
    SDL_SetHint(SDL_HINT_VIDEODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_AUDIODRIVER, "galnexus");
    SDL_SetHint(SDL_HINT_RENDER_DRIVER, "software");
    SDL_setenv("SDL_VIDEODRIVER", "galnexus", 1);
    SDL_setenv("SDL_AUDIODRIVER", "galnexus", 1);
    SDL_setenv("RENPY_RENDERER", "sw", 1);
    SDL_setenv("RENPY_SCALE_FACTOR", "1.0", 1);
    SDL_setenv("RENPY_DISABLE_FULLSCREEN", "1", 1);

    renpy_log(
        state,
        GAL_LOG_INFO,
        std::string("Initialized GalCoreRenPy (jit_available=")
            + (state->jitAvailable.load() ? "true" : "false")
            + ", jit_enabled="
            + (state->jitEnabled.load() ? "true" : "false")
            + ")"
    );

    *out_ctx = state;
    return GAL_OK;
}

static gal_result_t core_load_game(void *ctx, const gal_game_launch_params_t *params) {
    if (!ctx || !params || !params->game_root_path) return GAL_ERR_INVALID_ARG;
    auto *state = static_cast<RenPyCoreState *>(ctx);
    state->gamePath = params->game_root_path;
    state->customFontPath = (params->custom_font_path && params->custom_font_path[0] != '\0')
        ? params->custom_font_path
        : "";
    if (params->encoding_override && params->encoding_override[0] != '\0') {
        state->encodingOverride = params->encoding_override;
    }
    if (params->viewport_width > 0) state->viewportWidth.store(params->viewport_width);
    if (params->viewport_height > 0) state->viewportHeight.store(params->viewport_height);

    const bool is_selftest = contains_icase(params->entry_file_path, "selftest") ||
                             std::strcmp(params->game_root_path, "__selftest__") == 0;
    const bool force_py2 = contains_icase(params->entry_file_path, "py2") ||
                           contains_icase(params->encoding_override, "force_py2");

    if (!is_selftest && !dir_exists(state->gamePath) && !file_exists(state->gamePath)) {
        state->lastError = std::string("Ren'Py game path not found: ") + state->gamePath;
        renpy_log(state, GAL_LOG_ERROR, state->lastError);
        return GAL_ERR_IO;
    }

    gal_result_t vm_res = ensure_python_vm_initialized(state);
    if (vm_res != GAL_OK) {
        return vm_res;
    }

    if (is_selftest) {
        return run_python_selftest(state, force_py2);
    }

    if (state->workerThread.joinable()) {
        state->quitRequested.store(true);
        SDL_Event quit_ev{};
        quit_ev.type = SDL_QUIT;
        SDL_PushEvent(&quit_ev);
        state->workerThread.join();
    }

    state->quitRequested.store(false);
    state->workerFinished.store(false);
    state->lastError.clear();
    state->workerThread = std::thread(run_renpy_worker, state, force_py2);
    return GAL_OK;
}

static gal_result_t core_frame_step(void *ctx, double) {
    if (!ctx) return GAL_ERR_INVALID_ARG;
    auto *state = static_cast<RenPyCoreState *>(ctx);
    if (state->workerFinished.load()) {
        return state->lastError.empty() ? GAL_ERR_CANCELLED : GAL_ERR_RUNTIME_FAULT;
    }
    return GAL_OK;
}

static void push_sdl_key(SDL_Keycode sym, SDL_Scancode sc, bool press) {
    SDL_Event ev{};
    ev.type = press ? SDL_KEYDOWN : SDL_KEYUP;
    ev.key.state = press ? SDL_PRESSED : SDL_RELEASED;
    ev.key.keysym.sym = sym;
    ev.key.keysym.scancode = (sc == SDL_SCANCODE_UNKNOWN) ? SDL_GetScancodeFromKey(sym) : sc;
    SDL_PushEvent(&ev);
}

static void push_sdl_mouse_button(float norm_x, float norm_y, uint32_t w, uint32_t h, uint8_t btn, bool down) {
    int32_t px = static_cast<int32_t>(std::max(0.0f, std::min(1.0f, norm_x)) * static_cast<float>(w));
    int32_t py = static_cast<int32_t>(std::max(0.0f, std::min(1.0f, norm_y)) * static_cast<float>(h));

    SDL_Event mv{};
    mv.type = SDL_MOUSEMOTION;
    mv.motion.x = px;
    mv.motion.y = py;
    SDL_PushEvent(&mv);

    SDL_Event ev{};
    ev.type = down ? SDL_MOUSEBUTTONDOWN : SDL_MOUSEBUTTONUP;
    ev.button.button = btn;
    ev.button.state = down ? SDL_PRESSED : SDL_RELEASED;
    ev.button.clicks = 1;
    ev.button.x = px;
    ev.button.y = py;
    SDL_PushEvent(&ev);
}

static gal_result_t core_send_input(void *ctx, const gal_input_event_t *event) {
    if (!ctx || !event) return GAL_ERR_INVALID_ARG;
    auto *state = static_cast<RenPyCoreState *>(ctx);

    uint32_t w = state->viewportWidth.load() > 0 ? state->viewportWidth.load() : 1280u;
    uint32_t h = state->viewportHeight.load() > 0 ? state->viewportHeight.load() : 720u;
    gal_video_surface_t latest{};
    if (gal_sdl_host_get_latest_frame(&latest) && latest.width > 0 && latest.height > 0) {
        w = latest.width;
        h = latest.height;
    }

    const uint8_t mouseBtn = (event->pointer_id == 2) ? SDL_BUTTON_RIGHT : SDL_BUTTON_LEFT;

    switch (event->type) {
    case GAL_INPUT_POINTER_DOWN:
        push_sdl_mouse_button(event->x, event->y, w, h, mouseBtn, true);
        break;
    case GAL_INPUT_POINTER_UP:
        push_sdl_mouse_button(event->x, event->y, w, h, mouseBtn, false);
        break;
    case GAL_INPUT_POINTER_MOVE: {
        SDL_Event mv{};
        mv.type = SDL_MOUSEMOTION;
        mv.motion.x = static_cast<int32_t>(std::max(0.0f, std::min(1.0f, event->x)) * static_cast<float>(w));
        mv.motion.y = static_cast<int32_t>(std::max(0.0f, std::min(1.0f, event->y)) * static_cast<float>(h));
        SDL_PushEvent(&mv);
        break;
    }
    case GAL_INPUT_ACTION:
        switch (event->action) {
        case GAL_ACTION_CONFIRM:
            push_sdl_key(SDLK_RETURN, SDL_SCANCODE_RETURN, true);
            push_sdl_key(SDLK_RETURN, SDL_SCANCODE_RETURN, false);
            break;
        case GAL_ACTION_CANCEL_MENU:
            push_sdl_key(SDLK_ESCAPE, SDL_SCANCODE_ESCAPE, true);
            push_sdl_key(SDLK_ESCAPE, SDL_SCANCODE_ESCAPE, false);
            break;
        case GAL_ACTION_BACKLOG:
            push_sdl_key(SDLK_PAGEUP, SDL_SCANCODE_PAGEUP, true);
            push_sdl_key(SDLK_PAGEUP, SDL_SCANCODE_PAGEUP, false);
            break;
        case GAL_ACTION_SKIP_HOLD_START:
            push_sdl_key(SDLK_LCTRL, SDL_SCANCODE_LCTRL, true);
            break;
        case GAL_ACTION_SKIP_HOLD_END:
            push_sdl_key(SDLK_LCTRL, SDL_SCANCODE_LCTRL, false);
            break;
        case GAL_ACTION_AUTO_TOGGLE:
            push_sdl_key(SDLK_a, SDL_SCANCODE_A, true);
            push_sdl_key(SDLK_a, SDL_SCANCODE_A, false);
            break;
        case GAL_ACTION_HIDE_UI_TOGGLE:
            push_sdl_key(SDLK_h, SDL_SCANCODE_H, true);
            push_sdl_key(SDLK_h, SDL_SCANCODE_H, false);
            break;
        case GAL_ACTION_FORCE_SKIP_VIDEO:
            push_sdl_key(SDLK_ESCAPE, SDL_SCANCODE_ESCAPE, true);
            push_sdl_key(SDLK_ESCAPE, SDL_SCANCODE_ESCAPE, false);
            break;
        case GAL_ACTION_QUICK_SAVE:
            state->pendingSaveSlot.store(0);
            break;
        case GAL_ACTION_QUICK_LOAD:
            state->pendingLoadSlot.store(0);
            break;
        case GAL_ACTION_DPAD_UP:
            push_sdl_key(SDLK_UP, SDL_SCANCODE_UP, true);
            push_sdl_key(SDLK_UP, SDL_SCANCODE_UP, false);
            break;
        case GAL_ACTION_DPAD_DOWN:
            push_sdl_key(SDLK_DOWN, SDL_SCANCODE_DOWN, true);
            push_sdl_key(SDLK_DOWN, SDL_SCANCODE_DOWN, false);
            break;
        case GAL_ACTION_DPAD_LEFT:
            push_sdl_key(SDLK_LEFT, SDL_SCANCODE_LEFT, true);
            push_sdl_key(SDLK_LEFT, SDL_SCANCODE_LEFT, false);
            break;
        case GAL_ACTION_DPAD_RIGHT:
            push_sdl_key(SDLK_RIGHT, SDL_SCANCODE_RIGHT, true);
            push_sdl_key(SDLK_RIGHT, SDL_SCANCODE_RIGHT, false);
            break;
        default:
            break;
        }
        break;
    case GAL_INPUT_KEY_DOWN:
        push_sdl_key(static_cast<SDL_Keycode>(event->key_code), SDL_SCANCODE_UNKNOWN, true);
        break;
    case GAL_INPUT_KEY_UP:
        push_sdl_key(static_cast<SDL_Keycode>(event->key_code), SDL_SCANCODE_UNKNOWN, false);
        break;
    default:
        return GAL_ERR_INVALID_ARG;
    }
    return GAL_OK;
}

static gal_result_t core_get_video_surface(void *ctx, gal_video_surface_t *out_surface) {
    if (!ctx || !out_surface) return GAL_ERR_INVALID_ARG;
    gal_sdl_host_get_latest_frame(out_surface);
    return GAL_OK;
}

static uint32_t core_audio_callback(
    void *ctx, float *out_interleaved_pcm, uint32_t frame_count, uint32_t sample_rate, uint32_t channels
) {
    if (!ctx || !out_interleaved_pcm || frame_count == 0) return 0;
    return gal_sdl_host_pull_audio(out_interleaved_pcm, frame_count, sample_rate, channels);
}

static gal_result_t core_save_state(void *ctx, uint32_t slot, const char *) {
    if (!ctx) return GAL_ERR_INVALID_ARG;
    static_cast<RenPyCoreState *>(ctx)->pendingSaveSlot.store(static_cast<int>(slot));
    return GAL_OK;
}

static gal_result_t core_load_state(void *ctx, uint32_t slot, const char *) {
    if (!ctx) return GAL_ERR_INVALID_ARG;
    static_cast<RenPyCoreState *>(ctx)->pendingLoadSlot.store(static_cast<int>(slot));
    return GAL_OK;
}

static void core_notify_memory_pressure(void *ctx, gal_memory_pressure_t level) {
    if (!ctx) return;
    auto *state = static_cast<RenPyCoreState *>(ctx);
    state->pendingMemoryPressure.store(static_cast<int>(level));

    if (level >= GAL_MEM_PRESSURE_CRITICAL) {
        if (g_python_initialized.load() && Py_IsInitialized()) {
            PyGILState_STATE gil = PyGILState_Ensure();
            PyObject *boot = PyImport_ImportModule("gal_renpy_bootstrap");
            if (boot) {
                PyObject *fn = PyObject_GetAttrString(boot, "cleanup_game");
                if (fn) {
                    PyObject *rv = PyObject_CallNoArgs(fn);
                    Py_XDECREF(rv);
                    Py_DECREF(fn);
                }
                Py_DECREF(boot);
            } else {
                PyErr_Clear();
            }
            PyGILState_Release(gil);
        }
        malloc_zone_pressure_relief(nullptr, 0);
    }
}

static void core_notify_jit_state_changed(void *ctx, bool jit_available, bool jit_enabled, uint32_t code_cache_limit_mb) {
    if (!ctx) return;
    auto *state = static_cast<RenPyCoreState *>(ctx);
    state->jitAvailable.store(jit_available);
    state->jitEnabled.store(jit_enabled);
    if (code_cache_limit_mb > 0) {
        state->jitCacheLimitMB.store(code_cache_limit_mb);
    }
    renpy_log(
        state,
        GAL_LOG_INFO,
        std::string("Updated Ren'Py JIT state (available=")
            + (jit_available ? "true" : "false")
            + ", enabled="
            + (jit_enabled ? "true" : "false")
            + ")"
    );
}

static void core_set_text_hook(void *ctx, bool enabled) {
    if (!ctx) return;
    static_cast<RenPyCoreState *>(ctx)->textHookEnabled.store(enabled);
}

static void core_set_encoding_override(void *ctx, const char *encoding_name) {
    if (!ctx || !encoding_name) return;
    static_cast<RenPyCoreState *>(ctx)->encodingOverride = encoding_name;
}

static const char *core_get_last_error(void *ctx) {
    if (!ctx) return nullptr;
    auto *state = static_cast<RenPyCoreState *>(ctx);
    return state->lastError.empty() ? nullptr : state->lastError.c_str();
}

static void core_teardown(void *ctx) {
    if (!ctx) return;
    auto *state = static_cast<RenPyCoreState *>(ctx);

    state->quitRequested.store(true);
    SDL_Event quit_ev{};
    quit_ev.type = SDL_QUIT;
    SDL_PushEvent(&quit_ev);

    if (state->workerThread.joinable()) {
        state->workerThread.join();
    }

    if (g_python_initialized.load() && Py_IsInitialized()) {
        PyGILState_STATE gil = PyGILState_Ensure();
        PyObject *boot = PyImport_ImportModule("gal_renpy_bootstrap");
        if (boot) {
            PyObject *fn = PyObject_GetAttrString(boot, "cleanup_game");
            if (fn) {
                PyObject *rv = PyObject_CallNoArgs(fn);
                Py_XDECREF(rv);
                Py_DECREF(fn);
            }
            Py_DECREF(boot);
        } else {
            PyErr_Clear();
        }
        PyGILState_Release(gil);
    }

    gal_sdl_host_reset();
    {
        std::lock_guard<std::mutex> lk(g_active_state_mutex);
        if (g_active_state == state) {
            g_active_state = nullptr;
        }
    }
    delete state;
    malloc_zone_pressure_relief(nullptr, 0);
}

static const gal_core_vtable_t g_renpy_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.renpy",
        "Ren'Py 8 (CPython 3.12 + Py2 Compat)",
        "8.3.8",
        "MIT AND PSF-2.0",
        GAL_ENGINE_RENPY,
        GAL_JIT_BACKEND_CPYTHON_JIT,
        true,
        true
    },
    core_init,
    core_load_game,
    core_frame_step,
    core_send_input,
    core_get_video_surface,
    core_audio_callback,
    core_save_state,
    core_load_state,
    core_notify_memory_pressure,
    core_notify_jit_state_changed,
    core_set_text_hook,
    core_set_encoding_override,
    core_get_last_error,
    core_teardown
};

} /* namespace */

extern "C" GAL_API gal_result_t gal_core_renpy_register(void) {
    return gal_core_register_vtable(&g_renpy_vtable);
}
