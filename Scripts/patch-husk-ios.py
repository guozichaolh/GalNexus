#!/usr/bin/env python3
"""Apply idempotent iOS / GalNexus runtime patches to Leviidev/Husk translation layers."""

import pathlib
import sys

MARKER = "GALNEXUS_HUSK_IOS_PATCHED_V1"


def replace_once(path: pathlib.Path, old: str, new: str, label: str) -> str:
    text = path.read_text(encoding="utf-8")
    if old not in text:
        raise RuntimeError(f"Patch anchor '{label}' not found in {path}")
    return text.replace(old, new, 1)


def patch_file(path: pathlib.Path, fn) -> bool:
    text = path.read_text(encoding="utf-8")
    if MARKER in text:
        return False
    updated = fn(text)
    if updated == text:
        raise RuntimeError(f"Patch function produced no change for {path}")
    updated = f"/* {MARKER} */\n" + updated
    path.write_text(updated, encoding="utf-8")
    return True


def patch_xmem_h(txt: str) -> str:
    anchor = "void tl_xmem_flush(const void *rx, size_t bytes);"
    if anchor not in txt:
        raise RuntimeError("husk-tl-xmem.h anchor missing")
    return txt.replace(
        anchor,
        anchor + "\n\nvoid tl_xmem_set_policy(bool jit_allowed, size_t max_bytes);\nvoid tl_xmem_release(void);",
        1,
    )


def patch_xmem_c(txt: str) -> str:
    s1_old = "} g_x = { .lock = PTHREAD_MUTEX_INITIALIZER };"
    s1_new = (
        "} g_x = { .lock = PTHREAD_MUTEX_INITIALIZER };\n"
        "static bool g_x_jit_allowed = true;\n"
        "static size_t g_x_max_bytes = 48u << 20;"
    )
    if s1_old not in txt:
        raise RuntimeError("husk-tl-xmem.c state anchor missing")
    txt = txt.replace(s1_old, s1_new, 1)

    s2_old = "size >= (64u << 20); size /= 2"
    s2_new = "size >= (16u << 20); size /= 2"
    if s2_old not in txt:
        raise RuntimeError("husk-tl-xmem.c grant_self min size anchor missing")
    txt = txt.replace(s2_old, s2_new, 1)

    s3_old = "#if defined(__APPLE__) && !TARGET_OS_OSX"
    s3_new = "#if defined(__APPLE__) && !TARGET_OS_OSX && !TARGET_OS_SIMULATOR"
    if s3_old not in txt:
        raise RuntimeError("husk-tl-xmem.c simulator branch anchor missing")
    txt = txt.replace(s3_old, s3_new, 1)

    s4_old = "    g_x.rw = rw;\n    g_x.size = size;\n    return true;"
    s4_new = (
        "    g_x.rw = rw;\n"
        "    g_x.size = size;\n"
        "#if defined(__APPLE__)\n"
        "    if (!self_selftest(g_x.rx, g_x.rw)) {\n"
        "        munmap(base, size * 2);\n"
        "        g_x.rx = NULL;\n"
        "        g_x.rw = NULL;\n"
        "        g_x.size = 0;\n"
        "        return grant_self(size, err, errlen);\n"
        "    }\n"
        "#endif\n"
        "    return true;"
    )
    if s4_old not in txt:
        raise RuntimeError("husk-tl-xmem.c host selftest anchor missing")
    txt = txt.replace(s4_old, s4_new, 1)

    s5_old = (
        "    pthread_mutex_lock(&g_x.lock);\n"
        "    if (!g_x.open) {\n"
        "        char local[160] = \"\";\n"
        "        ok = open_platform(host_bytes, local, sizeof(local));"
    )
    s5_new = (
        "    pthread_mutex_lock(&g_x.lock);\n"
        "    if (!g_x_jit_allowed) {\n"
        "        pthread_mutex_unlock(&g_x.lock);\n"
        "        if (err && errlen) snprintf(err, errlen, \"JIT disabled by GalJITManager\");\n"
        "        return false;\n"
        "    }\n"
        "    if (g_x_max_bytes > 0 && host_bytes > g_x_max_bytes) {\n"
        "        host_bytes = g_x_max_bytes < (16u << 20) ? (16u << 20) : g_x_max_bytes;\n"
        "    }\n"
        "    if (!g_x.open) {\n"
        "        char local[160] = \"\";\n"
        "        ok = open_platform(host_bytes, local, sizeof(local));"
    )
    if s5_old not in txt:
        raise RuntimeError("husk-tl-xmem.c tl_xmem_open policy anchor missing")
    txt = txt.replace(s5_old, s5_new, 1)

    s6 = (
        "\n\nvoid tl_xmem_set_policy(bool jit_allowed, size_t max_bytes)\n"
        "{\n"
        "    pthread_mutex_lock(&g_x.lock);\n"
        "    g_x_jit_allowed = jit_allowed;\n"
        "    g_x_max_bytes = max_bytes;\n"
        "    pthread_mutex_unlock(&g_x.lock);\n"
        "}\n\n"
        "void tl_xmem_release(void)\n"
        "{\n"
        "    pthread_mutex_lock(&g_x.lock);\n"
        "    if (g_x.open && !g_x.shared && g_x.rx) {\n"
        "        munmap(g_x.rx, g_x.size * 2);\n"
        "    }\n"
        "    if (!g_x.shared) {\n"
        "        g_x.rx = NULL;\n"
        "        g_x.rw = NULL;\n"
        "        g_x.size = 0;\n"
        "        g_x.used = 0;\n"
        "        g_x.open = false;\n"
        "    } else {\n"
        "        g_x.used = 0;\n"
        "    }\n"
        "    pthread_mutex_unlock(&g_x.lock);\n"
        "}\n"
    )
    return txt + s6


def patch_egl_h(txt: str) -> str:
    anchor = "unsigned long tl_egl_frames_presented(void);"
    if anchor not in txt:
        raise RuntimeError("husk-tl-egl.h anchor missing")
    return txt.replace(
        anchor,
        anchor
        + "\n\ntypedef void (*tl_egl_capture_cb_t)(const void *rgba, int w, int h, bool flip, void *ud);\n"
        + "void tl_egl_set_capture_cb(tl_egl_capture_cb_t cb, void *ud);\n"
        + "void tl_egl_reset_session(void);",
        1,
    )


def patch_egl_c(txt: str) -> str:
    s1_old = "} E = { .lock = PTHREAD_MUTEX_INITIALIZER };"
    s1_new = (
        "} E = { .lock = PTHREAD_MUTEX_INITIALIZER };\n"
        "static tl_egl_capture_cb_t g_egl_capture_cb;\n"
        "static void *g_egl_capture_ud;"
    )
    if s1_old not in txt:
        raise RuntimeError("husk-tl-egl.c state anchor missing")
    txt = txt.replace(s1_old, s1_new, 1)

    s2_old = (
        "    snprintf(E.egl_path, sizeof(E.egl_path), \"%s\", egl_path);\n"
        "    snprintf(E.gles_path, sizeof(E.gles_path), \"%s\", gles_path ? gles_path : egl_path);\n"
        "    E.egl = dlopen(egl_path, RTLD_NOW | RTLD_LOCAL);\n"
        "    if (!E.egl) { tl_log_line(\"egl: cannot load %s: %s\", egl_path, dlerror()); pthread_mutex_unlock(&E.lock); return false; }\n"
        "    E.gles = gles_path ? dlopen(gles_path, RTLD_NOW | RTLD_LOCAL) : E.egl;\n"
        "    if (!E.gles) { tl_log_line(\"egl: cannot load %s: %s\", gles_path, dlerror()); pthread_mutex_unlock(&E.lock); return false; }"
    )
    s2_new = (
        "    if (!egl_path || !egl_path[0]) {\n"
        "        E.egl_path[0] = '\\0';\n"
        "        E.gles_path[0] = '\\0';\n"
        "        E.egl = RTLD_DEFAULT;\n"
        "        E.gles = (gles_path && gles_path[0]) ? dlopen(gles_path, RTLD_NOW | RTLD_LOCAL) : RTLD_DEFAULT;\n"
        "    } else {\n"
        "        snprintf(E.egl_path, sizeof(E.egl_path), \"%s\", egl_path);\n"
        "        snprintf(E.gles_path, sizeof(E.gles_path), \"%s\", (gles_path && gles_path[0]) ? gles_path : egl_path);\n"
        "        E.egl = dlopen(egl_path, RTLD_NOW | RTLD_LOCAL);\n"
        "        if (!E.egl) { tl_log_line(\"egl: cannot load %s: %s\", egl_path, dlerror()); pthread_mutex_unlock(&E.lock); return false; }\n"
        "        E.gles = (gles_path && gles_path[0]) ? dlopen(gles_path, RTLD_NOW | RTLD_LOCAL) : E.egl;\n"
        "        if (!E.gles) { tl_log_line(\"egl: cannot load %s: %s\", gles_path, dlerror()); pthread_mutex_unlock(&E.lock); return false; }\n"
        "    }"
    )
    if s2_old not in txt:
        raise RuntimeError("husk-tl-egl.c tl_egl_init anchor missing")
    txt = txt.replace(s2_old, s2_new, 1)

    s3_old = (
        "#define MAX_COMP_SURFACES 8\n"
        "static EGLSurface g_comp_surf[MAX_COMP_SURFACES];"
    )
    s3_new = (
        "#define MAX_COMP_SURFACES 8\n"
        "static EGLSurface g_comp_surf[MAX_COMP_SURFACES];\n"
        "#define MAX_OFFSCREEN_SURFACES 16\n"
        "static EGLSurface g_offscreen_surf[MAX_OFFSCREEN_SURFACES];\n"
        "static bool is_offscreen_surf(EGLSurface s)\n"
        "{\n"
        "    bool r = false;\n"
        "    pthread_mutex_lock(&g_tex_lock);\n"
        "    for (int i = 0; i < MAX_OFFSCREEN_SURFACES && s; i++) if (g_offscreen_surf[i] == s) r = true;\n"
        "    pthread_mutex_unlock(&g_tex_lock);\n"
        "    return r;\n"
        "}"
    )
    if s3_old not in txt:
        raise RuntimeError("husk-tl-egl.c MAX_COMP_SURFACES anchor missing")
    txt = txt.replace(s3_old, s3_new, 1)

    s4_old = (
        "    if (E.frame_dir[0] || g_offscreen_windows) {\n"
        "        EGLint pb[] = { EGL_WIDTH, tl_nwindow_width(win), EGL_HEIGHT, tl_nwindow_height(win), EGL_NONE };\n"
        "        EGLSurface s = a_eglCreatePbufferSurface(d, cfg, pb);"
    )
    s4_new = (
        "    void *native_layer = tl_nwindow_native(win);\n"
        "    if (E.frame_dir[0] || g_offscreen_windows || !native_layer) {\n"
        "        int pw = tl_nwindow_width(win); if (pw <= 0) pw = 1280;\n"
        "        int ph = tl_nwindow_height(win); if (ph <= 0) ph = 720;\n"
        "        EGLint pb[] = { EGL_WIDTH, pw, EGL_HEIGHT, ph, EGL_NONE };\n"
        "        EGLSurface s = a_eglCreatePbufferSurface(d, cfg, pb);\n"
        "        if (s) {\n"
        "            pthread_mutex_lock(&g_tex_lock);\n"
        "            for (int i = 0; i < MAX_OFFSCREEN_SURFACES; i++) if (!g_offscreen_surf[i]) { g_offscreen_surf[i] = s; break; }\n"
        "            pthread_mutex_unlock(&g_tex_lock);\n"
        "        }"
    )
    if s4_old not in txt:
        raise RuntimeError("husk-tl-egl.c CreateWindowSurface offscreen anchor missing")
    txt = txt.replace(s4_old, s4_new, 1)

    s5_old = "    for (int i = 0; i < MAX_COMP_SURFACES && s; i++) if (g_comp_surf[i] == s) { g_comp_surf[i] = NULL; comp = true; }"
    s5_new = (
        "    for (int i = 0; i < MAX_COMP_SURFACES && s; i++) if (g_comp_surf[i] == s) { g_comp_surf[i] = NULL; comp = true; }\n"
        "    for (int i = 0; i < MAX_OFFSCREEN_SURFACES && s; i++) if (g_offscreen_surf[i] == s) { g_offscreen_surf[i] = NULL; }"
    )
    if s5_old not in txt:
        raise RuntimeError("husk-tl-egl.c DestroySurface anchor missing")
    txt = txt.replace(s5_old, s5_new, 1)

    s6_old = "    if (E.frame_dir[0] && (n % (unsigned long)E.frame_every == 0 || n <= 3)) save_frame(d, s, n);\n    return E.frame_dir[0] ? EGL_TRUE : a_eglSwapBuffers(d, s);"
    s6_new = (
        "    if (is_offscreen_surf(s) || E.frame_dir[0]) {\n"
        "        if (g_egl_capture_cb) {\n"
        "            EGLint cw = 0, ch = 0;\n"
        "            const uint8_t *px = read_back(d, s, &cw, &ch);\n"
        "            if (px) g_egl_capture_cb(px, cw, ch, true, g_egl_capture_ud);\n"
        "        }\n"
        "        if (E.frame_dir[0] && (n % (unsigned long)E.frame_every == 0 || n <= 3)) save_frame(d, s, n);\n"
        "        return EGL_TRUE;\n"
        "    }\n"
        "    return a_eglSwapBuffers(d, s);"
    )
    if s6_old not in txt:
        raise RuntimeError("husk-tl-egl.c SwapBuffers anchor missing")
    txt = txt.replace(s6_old, s6_new, 1)

    s7_old = "if (real && dladdr(real, &di) && di.dli_fname && strcmp(di.dli_fname, E.gles_path) != 0 && strcmp(di.dli_fname, E.egl_path) != 0) real = NULL;"
    s7_new = (
        "if (real && dladdr(real, &di) && di.dli_fname) {\n"
        "            if (E.gles != RTLD_DEFAULT && strcmp(di.dli_fname, E.gles_path) != 0 && strcmp(di.dli_fname, E.egl_path) != 0) real = NULL;\n"
        "            else if (E.gles == RTLD_DEFAULT && strstr(di.dli_fname, \"/OpenGL.framework/\")) real = NULL;\n"
        "        }"
    )
    if s7_old not in txt:
        raise RuntimeError("husk-tl-egl.c dladdr guard anchor missing")
    txt = txt.replace(s7_old, s7_new, 1)

    s8 = (
        "\n\nvoid tl_egl_set_capture_cb(tl_egl_capture_cb_t cb, void *ud)\n"
        "{\n"
        "    g_egl_capture_cb = cb;\n"
        "    g_egl_capture_ud = ud;\n"
        "}\n\n"
        "void tl_egl_reset_session(void)\n"
        "{\n"
        "    pthread_mutex_lock(&g_tex_lock);\n"
        "    memset(g_tex_surf, 0, sizeof(g_tex_surf));\n"
        "    memset(g_comp_surf, 0, sizeof(g_comp_surf));\n"
        "    memset(g_offscreen_surf, 0, sizeof(g_offscreen_surf));\n"
        "    pthread_mutex_unlock(&g_tex_lock);\n"
        "    atomic_store(&E.presented, 0);\n"
        "}\n"
    )
    return txt + s8


def patch_vulkan_m(txt: str) -> str:
    old = (
        "    V.lib = V.have_path ? dlopen(V.path, RTLD_NOW | RTLD_LOCAL) : RTLD_DEFAULT;\n"
        "    V.gipa = V.lib ? (pfn_gipa)dlsym(V.lib, \"vkGetInstanceProcAddr\") : NULL;\n"
        "    tl_log_line(\"vulkan: %s\", V.gipa ? (V.have_path ? V.path : \"MoltenVK linked into the process\") : \"MoltenVK not found\");\n"
        "}\n"
        "static bool vk_ready(void) { pthread_once(&V.once, vk_load); return V.gipa != NULL; }\n"
        "bool tl_vk_available(void) { return V.have_path && vk_ready(); }"
    )
    new = (
        "    V.lib = V.have_path ? dlopen(V.path, RTLD_NOW | RTLD_LOCAL) : RTLD_DEFAULT;\n"
        "    V.gipa = V.lib ? (pfn_gipa)dlsym(V.lib, \"vkGetInstanceProcAddr\") : NULL;\n"
        "    if (!V.have_path && !V.gipa) {\n"
        "        void *mvk = dlopen(\"@rpath/MoltenVK.framework/MoltenVK\", RTLD_NOW | RTLD_LOCAL);\n"
        "        if (mvk) {\n"
        "            V.lib = mvk;\n"
        "            V.gipa = (pfn_gipa)dlsym(V.lib, \"vkGetInstanceProcAddr\");\n"
        "        }\n"
        "    }\n"
        "    tl_log_line(\"vulkan: %s\", V.gipa ? (V.have_path ? V.path : \"MoltenVK loaded\") : \"MoltenVK not found\");\n"
        "}\n"
        "static bool vk_ready(void) { pthread_once(&V.once, vk_load); return V.gipa != NULL; }\n"
        "bool tl_vk_available(void) { return vk_ready(); }"
    )
    if old not in txt:
        raise RuntimeError("husk-tl-vulkan.m anchor missing")
    return txt.replace(old, new, 1)


def patch_bionic_ndk_c(txt: str) -> str:
    s1_old = (
        "typedef struct tl_nwindow { atomic_int refs; int width, height, format; void *layer; jobj *texture; void *bits; } tl_nwindow;\n"
        "static tl_nwindow g_window = { 1, 1080, 2400, 1, NULL, NULL, NULL };"
    )
    s1_new = (
        "typedef struct tl_nwindow { atomic_int refs; int width, height, format; void *layer; jobj *texture; void *bits; size_t bits_cap; } tl_nwindow;\n"
        "static tl_nwindow g_window = { 1, 1080, 2400, 1, NULL, NULL, NULL, 0 };\n"
        "typedef void (*tl_nwindow_post_cb_t)(const void *rgba, int w, int h, bool flip, void *ud);\n"
        "static tl_nwindow_post_cb_t g_nwindow_post_cb;\n"
        "static void *g_nwindow_post_ud;\n"
        "static atomic_ulong g_nwindow_sw_frames;\n"
        "void tl_nwindow_set_post_callback(tl_nwindow_post_cb_t cb, void *ud) { g_nwindow_post_cb = cb; g_nwindow_post_ud = ud; }\n"
        "unsigned long tl_nwindow_sw_frames(void) { return atomic_load(&g_nwindow_sw_frames); }\n"
        "void tl_nwindow_reset(void) { free(g_window.bits); g_window.bits = NULL; g_window.bits_cap = 0; g_window.layer = NULL; atomic_store(&g_nwindow_sw_frames, 0); }\n"
        "void tl_inq_reset(void)\n"
        "{\n"
        "    pthread_mutex_lock(&IQ.mu);\n"
        "    tl_ievent *e = IQ.head;\n"
        "    while (e) { tl_ievent *nx = e->next; free(e); e = nx; }\n"
        "    IQ.head = NULL; IQ.tail = NULL; IQ.attached = false; IQ.nptr = 0;\n"
        "    pthread_mutex_unlock(&IQ.mu);\n"
        "}"
    )
    if s1_old not in txt:
        raise RuntimeError("husk-tl-bionic-ndk.c tl_nwindow anchor missing")
    txt = txt.replace(s1_old, s1_new, 1)

    s2_old = (
        "void tl_nwindow_post(void *window, const void *rgba, int w, int h, bool flip)\n"
        "{\n"
        "    tl_nwindow *win = window;\n"
        "    if (!win || !win->texture) return;"
    )
    s2_new = (
        "void tl_nwindow_post(void *window, const void *rgba, int w, int h, bool flip)\n"
        "{\n"
        "    atomic_fetch_add(&g_nwindow_sw_frames, 1);\n"
        "    if (g_nwindow_post_cb) g_nwindow_post_cb(rgba, w, h, flip, g_nwindow_post_ud);\n"
        "    tl_nwindow *win = window;\n"
        "    if (!win || !win->texture) return;"
    )
    if s2_old not in txt:
        raise RuntimeError("husk-tl-bionic-ndk.c tl_nwindow_post anchor missing")
    txt = txt.replace(s2_old, s2_new, 1)

    s3_old = (
        "static int b_ANativeWindow_lock(tl_nwindow *w, tl_nwbuffer *out, void *dirty)\n"
        "{\n"
        "    (void)dirty;\n"
        "    if (!w || !w->texture || !out) return -22;\n"
        "    if (!w->bits) w->bits = calloc((size_t)w->width * w->height, 4);\n"
        "    if (!w->bits) return -12;\n"
        "    out->width = w->width; out->height = w->height; out->stride = w->width; out->format = 1; out->bits = w->bits;\n"
        "    return 0;\n"
        "}\n"
        "static int b_ANativeWindow_unlockAndPost(tl_nwindow *w)\n"
        "{\n"
        "    if (!w || !w->texture || !w->bits) return -22;\n"
        "    tl_nwindow_post(w, w->bits, w->width, w->height, false);\n"
        "    return 0;\n"
        "}"
    )
    s3_new = (
        "static int b_ANativeWindow_lock(tl_nwindow *w, tl_nwbuffer *out, void *dirty)\n"
        "{\n"
        "    (void)dirty;\n"
        "    if (!w || !out || w->width <= 0 || w->height <= 0) return -22;\n"
        "    size_t need = (size_t)w->width * (size_t)w->height * 4;\n"
        "    if (!w->bits || w->bits_cap < need) {\n"
        "        void *nb = realloc(w->bits, need);\n"
        "        if (!nb) return -12;\n"
        "        if (need > w->bits_cap) memset((uint8_t *)nb + w->bits_cap, 0, need - w->bits_cap);\n"
        "        w->bits = nb;\n"
        "        w->bits_cap = need;\n"
        "    }\n"
        "    out->width = w->width; out->height = w->height; out->stride = w->width; out->format = 1; out->bits = w->bits;\n"
        "    return 0;\n"
        "}\n"
        "static int b_ANativeWindow_unlockAndPost(tl_nwindow *w)\n"
        "{\n"
        "    if (!w || !w->bits) return -22;\n"
        "    tl_nwindow_post(w, w->bits, w->width, w->height, false);\n"
        "    return 0;\n"
        "}"
    )
    if s3_old not in txt:
        raise RuntimeError("husk-tl-bionic-ndk.c ANativeWindow_lock anchor missing")
    txt = txt.replace(s3_old, s3_new, 1)

    s4_old = "if (w && w != &g_window && width > 0 && height > 0 && (width != w->width || height != w->height)) { w->width = width; w->height = height; free(w->bits); w->bits = NULL; }"
    s4_new = "if (w && width > 0 && height > 0 && width <= 2048 && height <= 2048 && (width != w->width || height != w->height)) { w->width = width; w->height = height; free(w->bits); w->bits = NULL; w->bits_cap = 0; }"
    if s4_old not in txt:
        raise RuntimeError("husk-tl-bionic-ndk.c setBuffersGeometry anchor missing")
    return txt.replace(s4_old, s4_new, 1)


def patch_audio_h(txt: str) -> str:
    anchor = "void tl_audio_set_paused(bool paused);"
    if anchor not in txt:
        raise RuntimeError("husk-tl-audio.h anchor missing")
    return txt.replace(
        anchor,
        anchor
        + "\n\ntypedef void (*tl_audio_tap_cb_t)(const int16_t *samples, int frames, int channels, int rate, void *ud);\n"
        + "void tl_audio_set_tap(tl_audio_tap_cb_t cb, void *ud, bool pull_only);\n"
        + "void tl_audio_teardown(void);",
        1,
    )


def patch_audio_c(txt: str) -> str:
    s1_old = "} A = { .mu = PTHREAD_MUTEX_INITIALIZER, .cv = PTHREAD_COND_INITIALIZER };"
    s1_new = (
        "} A = { .mu = PTHREAD_MUTEX_INITIALIZER, .cv = PTHREAD_COND_INITIALIZER };\n"
        "static tl_audio_tap_cb_t g_audio_tap;\n"
        "static void *g_audio_tap_ud;\n"
        "static bool g_audio_pull_only;"
    )
    if s1_old not in txt:
        raise RuntimeError("husk-tl-audio.c state anchor missing")
    txt = txt.replace(s1_old, s1_new, 1)

    s2_old = "static void host_write(const int16_t *samples, int frames, int channels, int rate)\n{"
    s2_new = (
        "static void host_write(const int16_t *samples, int frames, int channels, int rate)\n"
        "{\n"
        "    if (g_audio_tap && samples && frames > 0 && channels > 0) {\n"
        "        g_audio_tap(samples, frames, channels, rate > 0 ? rate : 48000, g_audio_tap_ud);\n"
        "    }\n"
        "    if (g_audio_pull_only) {\n"
        "        return;\n"
        "    }"
    )
    if s2_old not in txt:
        raise RuntimeError("husk-tl-audio.c host_write anchor missing")
    txt = txt.replace(s2_old, s2_new, 1)

    s3 = (
        "\n\nvoid tl_audio_set_tap(tl_audio_tap_cb_t cb, void *ud, bool pull_only)\n"
        "{\n"
        "    g_audio_tap = cb;\n"
        "    g_audio_tap_ud = ud;\n"
        "    g_audio_pull_only = pull_only;\n"
        "}\n\n"
        "void tl_audio_teardown(void)\n"
        "{\n"
        "    pthread_mutex_lock(&A.mu);\n"
        "    AudioQueueRef q = A.q;\n"
        "    A.q = NULL;\n"
        "    A.paused = false;\n"
        "    A.failed = false;\n"
        "    A.head = 0;\n"
        "    A.count = 0;\n"
        "    pthread_cond_broadcast(&A.cv);\n"
        "    pthread_mutex_unlock(&A.mu);\n"
        "    if (q) {\n"
        "        AudioQueueStop(q, true);\n"
        "        AudioQueueDispose(q, true);\n"
        "    }\n"
        "    pthread_mutex_lock(&A.mu);\n"
        "    free(A.ring);\n"
        "    A.ring = NULL;\n"
        "    A.rate = 0;\n"
        "    A.channels = 0;\n"
        "    pthread_mutex_unlock(&A.mu);\n"
        "    tl_cocos_audio_hook = NULL;\n"
        "}\n"
    )
    return txt + s3


def patch_opensles_c(txt: str) -> str:
    s1_old = "/* ---- SLObjectItf */"
    s1_new = (
        "static pthread_mutex_t g_sl_players_mu = PTHREAD_MUTEX_INITIALIZER;\n"
        "static sl_object *g_sl_players[16];\n"
        "static void register_player(sl_object *o)\n"
        "{\n"
        "    pthread_mutex_lock(&g_sl_players_mu);\n"
        "    for (int i = 0; i < 16; i++) if (!g_sl_players[i]) { g_sl_players[i] = o; break; }\n"
        "    pthread_mutex_unlock(&g_sl_players_mu);\n"
        "}\n"
        "static void unregister_player(sl_object *o)\n"
        "{\n"
        "    pthread_mutex_lock(&g_sl_players_mu);\n"
        "    for (int i = 0; i < 16; i++) if (g_sl_players[i] == o) g_sl_players[i] = NULL;\n"
        "    pthread_mutex_unlock(&g_sl_players_mu);\n"
        "}\n"
        "/* ---- SLObjectItf */"
    )
    if s1_old not in txt:
        raise RuntimeError("husk-tl-opensles.c SLObjectItf anchor missing")
    txt = txt.replace(s1_old, s1_new, 1)

    s2_old = "    if (o->kind == K_PLAYER) player_stop_thread(o);\n    free(o);"
    s2_new = "    if (o->kind == K_PLAYER) { unregister_player(o); player_stop_thread(o); }\n    free(o);"
    if s2_old not in txt:
        raise RuntimeError("husk-tl-opensles.c o_Destroy anchor missing")
    txt = txt.replace(s2_old, s2_new, 1)

    s3_old = "    atomic_store(&o->play_state, SL_STOPPED);\n    tl_log_line(\"opensl: audio player"
    s3_new = "    atomic_store(&o->play_state, SL_STOPPED);\n    register_player(o);\n    tl_log_line(\"opensl: audio player"
    if s3_old not in txt:
        raise RuntimeError("husk-tl-opensles.c CreateAudioPlayer anchor missing")
    txt = txt.replace(s3_old, s3_new, 1)

    s4 = (
        "\n\nvoid tl_opensles_stop_all(void)\n"
        "{\n"
        "    sl_object *snapshot[16] = { NULL };\n"
        "    pthread_mutex_lock(&g_sl_players_mu);\n"
        "    for (int i = 0; i < 16; i++) { snapshot[i] = g_sl_players[i]; g_sl_players[i] = NULL; }\n"
        "    pthread_mutex_unlock(&g_sl_players_mu);\n"
        "    for (int i = 0; i < 16; i++) {\n"
        "        if (snapshot[i]) player_stop_thread(snapshot[i]);\n"
        "    }\n"
        "}\n"
    )
    return txt + s4


def patch_nativeactivity_h(txt: str) -> str:
    anchor = "void tl_na_set_paused(bool paused);"
    if anchor not in txt:
        raise RuntimeError("husk-tl-nativeactivity.h anchor missing")
    return txt.replace(
        anchor,
        anchor + "\nvoid tl_na_stop(void);\nbool tl_na_ready(void);",
        1,
    )


def patch_nativeactivity_c(txt: str) -> str:
    s1_old = "} N;"
    s1_new = "} N;\nstatic atomic_bool g_na_stop;\nstatic atomic_bool g_na_ready;\nstatic bool g_na_thread_started;"
    if s1_old not in txt:
        raise RuntimeError("husk-tl-nativeactivity.c N anchor missing")
    txt = txt.replace(s1_old, s1_new, 1)

    s2_old = "bool tl_na_start(const tl_ga_config *cfg)\n{\n    N.cfg = *cfg;"
    s2_new = (
        "bool tl_na_start(const tl_ga_config *cfg)\n"
        "{\n"
        "    memset(&N, 0, sizeof(N));\n"
        "    atomic_store(&g_na_stop, false);\n"
        "    atomic_store(&g_na_ready, false);\n"
        "    g_na_thread_started = false;\n"
        "    N.cfg = *cfg;"
    )
    if s2_old not in txt:
        raise RuntimeError("husk-tl-nativeactivity.c tl_na_start anchor missing")
    txt = txt.replace(s2_old, s2_new, 1)

    s3_old = "    if (cfg->angle_egl && !tl_egl_init(cfg->angle_egl, cfg->angle_gles, cfg->frame_dir, cfg->frame_every)) return false;"
    s3_new = "    tl_egl_init(cfg->angle_egl, cfg->angle_gles, cfg->frame_dir, cfg->frame_every);"
    if s3_old not in txt:
        raise RuntimeError("husk-tl-nativeactivity.c angle_egl anchor missing")
    txt = txt.replace(s3_old, s3_new, 1)

    s4_old = (
        "    tl_log_line(\"ue4: lifecycle delivered\");\n\n"
        "    /* The activity's message loop: nothing to serve beyond keeping the thread (and its looper) alive. */\n"
        "    int (*poll_once)(int, int *, int *, void **) = tl_bionic_find(\"ALooper_pollOnce\");\n"
        "    for (;;) { poll_once(200, NULL, NULL, NULL); if (tl_jni_pending()) tl_jni_clear(); }\n"
        "    return NULL;"
    )
    s4_new = (
        "    atomic_store(&g_na_ready, true);\n"
        "    tl_log_line(\"ue4: lifecycle delivered\");\n\n"
        "    int (*poll_once)(int, int *, int *, void **) = tl_bionic_find(\"ALooper_pollOnce\");\n"
        "    while (!atomic_load(&g_na_stop)) {\n"
        "        poll_once(25, NULL, NULL, NULL);\n"
        "        if (tl_jni_pending()) tl_jni_clear();\n"
        "    }\n"
        "    if (N.callbacks.onWindowFocusChanged) N.callbacks.onWindowFocusChanged(&N.na, 0);\n"
        "    if (N.callbacks.onPause) N.callbacks.onPause(&N.na);\n"
        "    if (N.callbacks.onNativeWindowDestroyed) N.callbacks.onNativeWindowDestroyed(&N.na, N.window);\n"
        "    if (N.callbacks.onInputQueueDestroyed) N.callbacks.onInputQueueDestroyed(&N.na, (void *)&N);\n"
        "    if (N.callbacks.onStop) N.callbacks.onStop(&N.na);\n"
        "    if (N.callbacks.onDestroy) N.callbacks.onDestroy(&N.na);\n"
        "    atomic_store(&g_na_ready, false);\n"
        "    return NULL;"
    )
    if s4_old not in txt:
        raise RuntimeError("husk-tl-nativeactivity.c ui_main loop anchor missing")
    txt = txt.replace(s4_old, s4_new, 1)

    s5_old = "    if (pthread_create(&N.ui, &a, ui_main, NULL) != 0) return false;\n    return true;"
    s5_new = (
        "    if (pthread_create(&N.ui, &a, ui_main, NULL) != 0) { pthread_attr_destroy(&a); return false; }\n"
        "    pthread_attr_destroy(&a);\n"
        "    g_na_thread_started = true;\n"
        "    return true;"
    )
    if s5_old not in txt:
        raise RuntimeError("husk-tl-nativeactivity.c tl_na_run anchor missing")
    txt = txt.replace(s5_old, s5_new, 1)

    s6_old = "unsigned long tl_na_frames(void) { return tl_egl_frames_presented() + tl_vk_frames_presented(); }"
    s6_new = (
        "unsigned long tl_nwindow_sw_frames(void);\n"
        "void tl_inq_reset(void);\n"
        "unsigned long tl_na_frames(void) { return tl_egl_frames_presented() + tl_vk_frames_presented() + tl_nwindow_sw_frames(); }\n"
        "bool tl_na_ready(void) { return atomic_load(&g_na_ready); }\n"
        "void tl_na_stop(void)\n"
        "{\n"
        "    atomic_store(&g_na_stop, true);\n"
        "    if (g_na_thread_started) {\n"
        "        pthread_join(N.ui, NULL);\n"
        "        g_na_thread_started = false;\n"
        "    }\n"
        "    tl_inq_reset();\n"
        "    atomic_store(&g_na_ready, false);\n"
        "    memset(&N, 0, sizeof(N));\n"
        "}"
    )
    if s6_old not in txt:
        raise RuntimeError("husk-tl-nativeactivity.c tl_na_frames anchor missing")
    return txt.replace(s6_old, s6_new, 1)


def patch_load_c(txt: str) -> str:
    s1_old = "int tl_log_sink_fd = -1;"
    s1_new = (
        "int tl_log_sink_fd = -1;\n"
        "typedef void (*tl_log_cb_t)(const char *line, void *ud);\n"
        "static tl_log_cb_t g_tl_log_cb;\n"
        "static void *g_tl_log_ud;\n"
        "void tl_set_log_callback(tl_log_cb_t cb, void *ud) { g_tl_log_cb = cb; g_tl_log_ud = ud; }"
    )
    if s1_old not in txt:
        raise RuntimeError("husk-tl-load.c sink anchor missing")
    txt = txt.replace(s1_old, s1_new, 1)

    s2_old = "    fputs(line, stderr);"
    s2_new = (
        "    fputs(line, stderr);\n"
        "    if (g_tl_log_cb) g_tl_log_cb(line, g_tl_log_ud);"
    )
    if s2_old not in txt:
        raise RuntimeError("husk-tl-load.c fputs anchor missing")
    return txt.replace(s2_old, s2_new, 1)


def patch_unity_app_c(txt: str) -> str:
    txt = txt.replace('#include "husk-console-host.h"\n', "", 1)
    old = "    return husk_console_loaded_game();   /* a console game holds the JIT region too */"
    if old not in txt:
        raise RuntimeError("husk-tl-unity-app.c console hook anchor missing")
    return txt.replace(old, "    return NULL;", 1)


def patch_jni_hle_c(txt: str) -> str:
    old = "bool tl_jni_load_library(const char *base) { return load_native_library(base); }"
    if old not in txt:
        raise RuntimeError("husk-tl-jni-hle.c tl_jni_load_library anchor missing")
    new = (
        "bool tl_jni_load_library(const char *base) { return load_native_library(base); }\n"
        "void tl_jni_hle_reset_onload(void)\n"
        "{\n"
        "    pthread_mutex_lock(&g_onload_mu);\n"
        "    g_nonload = 0;\n"
        "    memset(g_onload_done, 0, sizeof(g_onload_done));\n"
        "    pthread_mutex_unlock(&g_onload_mu);\n"
        "}"
    )
    return txt.replace(old, new, 1)


def patch_ld_c(txt: str) -> str:
    s1_old = "    tl_a32_reset();"
    s1_new = "    void tl_jni_hle_reset_onload(void);\n    tl_jni_hle_reset_onload();\n    tl_a32_reset();"
    if s1_old not in txt:
        raise RuntimeError("husk-tl-ld.c tl_ld_reset_session anchor missing")
    txt = txt.replace(s1_old, s1_new, 1)

    s2_old = (
        "    if (!xmem) {   /* only libraries made ahead of time (tl_ld_set_aot_dir) can load: map_library says which cannot */\n"
        "        static bool said;\n"
        "        if (!said) { said = true; tl_log_line(\"ld: no executable memory (%s): only libraries made into dylibs ahead of time can load\", e); }\n"
        "    }"
    )
    s2_new = (
        "    if (!xmem) {   /* only libraries made ahead of time (tl_ld_set_aot_dir) can load: map_library says which cannot */\n"
        "        tl_log_line(\"ld: no executable memory (%s): using AOT/non-JIT path\", e);\n"
        "    }"
    )
    if s2_old not in txt:
        raise RuntimeError("husk-tl-ld.c xmem log anchor missing")
    return txt.replace(s2_old, s2_new, 1)


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(f"Usage: {sys.argv[0]} <husk_src_dir>")
    root = pathlib.Path(sys.argv[1])
    tl = root / "src" / "translation-layer"
    tln = root / "src" / "translation-layer-next"
    if not tl.is_dir() or not tln.is_dir():
        raise RuntimeError(f"Expected Husk translation-layer directories under {root}")

    targets = [
        (tln / "husk-tl-xmem.h", patch_xmem_h),
        (tln / "husk-tl-xmem.c", patch_xmem_c),
        (tln / "husk-tl-egl.h", patch_egl_h),
        (tln / "husk-tl-egl.c", patch_egl_c),
        (tln / "husk-tl-vulkan.m", patch_vulkan_m),
        (tln / "husk-tl-bionic-ndk.c", patch_bionic_ndk_c),
        (tln / "husk-tl-audio.h", patch_audio_h),
        (tln / "husk-tl-audio.c", patch_audio_c),
        (tln / "husk-tl-opensles.c", patch_opensles_c),
        (tln / "husk-tl-nativeactivity.h", patch_nativeactivity_h),
        (tln / "husk-tl-nativeactivity.c", patch_nativeactivity_c),
        (tl / "husk-tl-load.c", patch_load_c),
        (tln / "husk-tl-unity-app.c", patch_unity_app_c),
        (tln / "husk-tl-jni-hle.c", patch_jni_hle_c),
        (tln / "husk-tl-ld.c", patch_ld_c),
    ]
    changed = 0
    for p, fn in targets:
        if patch_file(p, fn):
            changed += 1
    print(f"Husk iOS patches ensured ({changed} files updated, marker={MARKER}).")


if __name__ == "__main__":
    main()
