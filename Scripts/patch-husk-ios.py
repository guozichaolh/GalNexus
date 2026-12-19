#!/usr/bin/env python3
"""Apply idempotent iOS / GalNexus runtime patches to Leviidev/Husk translation layers."""

import pathlib
import sys

MARKER = "GALNEXUS_HUSK_IOS_PATCHED_V4"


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
    txt = txt.replace(s4_old, s4_new, 1)

    s5_old = "static int b_AAudio_createStreamBuilder"
    s5_new = (
        "static pthread_mutex_t g_aa_mu = PTHREAD_MUTEX_INITIALIZER;\n"
        "static struct aa_stream *g_aa_streams[16];\n"
        "static void register_aa_stream(struct aa_stream *s)\n"
        "{\n"
        "    pthread_mutex_lock(&g_aa_mu);\n"
        "    for (int i = 0; i < 16; i++) if (!g_aa_streams[i]) { g_aa_streams[i] = s; break; }\n"
        "    pthread_mutex_unlock(&g_aa_mu);\n"
        "}\n"
        "static void unregister_aa_stream(struct aa_stream *s)\n"
        "{\n"
        "    pthread_mutex_lock(&g_aa_mu);\n"
        "    for (int i = 0; i < 16; i++) if (g_aa_streams[i] == s) g_aa_streams[i] = NULL;\n"
        "    pthread_mutex_unlock(&g_aa_mu);\n"
        "}\n"
        "static int b_AAudio_createStreamBuilder"
    )
    if s5_old not in txt:
        raise RuntimeError("husk-tl-bionic-ndk.c AAudio_createStreamBuilder anchor missing")
    txt = txt.replace(s5_old, s5_new, 1)

    s6_old = "    *out = s;\n    tl_log_line(\"aaudio: stream opened"
    s6_new = "    register_aa_stream(s);\n    *out = s;\n    tl_log_line(\"aaudio: stream opened"
    if s6_old not in txt:
        raise RuntimeError("husk-tl-bionic-ndk.c openStream anchor missing")
    txt = txt.replace(s6_old, s6_new, 1)

    s7_old = "static int b_AAudioStream_close(aa_stream *s) { aa_stop(s, AA_STATE_CLOSED); free(s); return AA_OK; }"
    s7_new = (
        "static int b_AAudioStream_close(aa_stream *s) { unregister_aa_stream(s); aa_stop(s, AA_STATE_CLOSED); free(s); return AA_OK; }\n"
        "void tl_aaudio_stop_all(void)\n"
        "{\n"
        "    aa_stream *snap[16] = { NULL };\n"
        "    pthread_mutex_lock(&g_aa_mu);\n"
        "    for (int i = 0; i < 16; i++) { snap[i] = g_aa_streams[i]; g_aa_streams[i] = NULL; }\n"
        "    pthread_mutex_unlock(&g_aa_mu);\n"
        "    for (int i = 0; i < 16; i++) {\n"
        "        if (snap[i]) aa_stop(snap[i], AA_STATE_STOPPED);\n"
        "    }\n"
        "}"
    )
    if s7_old not in txt:
        raise RuntimeError("husk-tl-bionic-ndk.c AAudioStream_close anchor missing")
    return txt.replace(s7_old, s7_new, 1)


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
    txt = txt.replace(s6_old, s6_new, 1)

    s7_old = '#include "husk-tl-bionic.h"'
    s7_new = '#include "husk-tl-bionic.h"\n#include "husk-tl-arm32.h"'
    if s7_old not in txt:
        raise RuntimeError("husk-tl-nativeactivity.c bionic include anchor missing")
    txt = txt.replace(s7_old, s7_new, 1)

    s8_old = (
        "    jobj *assets = tl_hle_assets();\n"
        "    void *(*from_java)(void *, void *) = tl_bionic_find(\"AAssetManager_fromJava\");"
    )
    s8_new = (
        "    jobj *assets = tl_hle_assets();\n"
        "    void *(*from_java)(void *, void *) = tl_bionic_find(\"AAssetManager_fromJava\");\n"
        "    if (tl_a32_is_fn(on_create)) {\n"
        "        uint32_t cb32_va = tl_a32_alloc(72);\n"
        "        uint32_t na32_va = tl_a32_alloc(40);\n"
        "        uint32_t idir_va = tl_a32_alloc((uint32_t)strlen(N.internal_dir) + 1);\n"
        "        uint32_t edir_va = tl_a32_alloc((uint32_t)strlen(N.ext_dir) + 1);\n"
        "        uint32_t odir_va = tl_a32_alloc((uint32_t)strlen(N.obb_dir) + 1);\n"
        "        if (cb32_va && na32_va) {\n"
        "            if (idir_va) memcpy(tl_a32_host(idir_va), N.internal_dir, strlen(N.internal_dir) + 1);\n"
        "            if (edir_va) memcpy(tl_a32_host(edir_va), N.ext_dir, strlen(N.ext_dir) + 1);\n"
        "            if (odir_va) memcpy(tl_a32_host(odir_va), N.obb_dir, strlen(N.obb_dir) + 1);\n"
        "            void *host_am = from_java ? from_java(env, assets) : NULL;\n"
        "            uint32_t am_h = tl_a32_intern_host(host_am);\n"
        "            uint32_t *na32 = (uint32_t *)tl_a32_host(na32_va);\n"
        "            memset(na32, 0, 40);\n"
        "            memset(tl_a32_host(cb32_va), 0, 72);\n"
        "            na32[0] = cb32_va;\n"
        "            na32[1] = tl_a32_vm_va();\n"
        "            na32[2] = tl_a32_env_va();\n"
        "            na32[3] = tl_a32_ref(activity);\n"
        "            na32[4] = idir_va;\n"
        "            na32[5] = edir_va;\n"
        "            na32[6] = 34;\n"
        "            na32[7] = 0;\n"
        "            na32[8] = am_h;\n"
        "            na32[9] = odir_va;\n"
        "            tl_log_line(\"a32: ANativeActivity_onCreate\");\n"
        "            tl_a32_call(tl_a32_va(on_create), na32_va, 0, 0, 0);\n"
        "            if (tl_jni_pending()) { tl_jni_clear(); }\n"
        "            N.window = tl_nwindow_get();\n"
        "            uint32_t win_h = tl_a32_intern_host(N.window);\n"
        "            uint32_t iq_h = tl_a32_intern_host((void *)&N);\n"
        "            uint32_t cur_cb_va = *(uint32_t *)tl_a32_host(na32_va);\n"
        "            uint32_t *cbs = cur_cb_va ? (uint32_t *)tl_a32_host(cur_cb_va) : NULL;\n"
        "            if (cbs && cbs[0]) tl_a32_call(cbs[0], na32_va, 0, 0, 0);\n"
        "            if (cbs && cbs[1]) tl_a32_call(cbs[1], na32_va, 0, 0, 0);\n"
        "            if (cbs && cbs[11]) tl_a32_call(cbs[11], na32_va, iq_h, 0, 0);\n"
        "            if (cbs && cbs[7]) tl_a32_call(cbs[7], na32_va, win_h, 0, 0);\n"
        "            if (cbs && cbs[8]) tl_a32_call(cbs[8], na32_va, win_h, 0, 0);\n"
        "            if (cbs && cbs[6]) tl_a32_call(cbs[6], na32_va, 1, 0, 0);\n"
        "            atomic_store(&g_na_ready, true);\n"
        "            tl_log_line(\"a32: lifecycle delivered\");\n"
        "            int (*poll_once)(int, int *, int *, void **) = tl_bionic_find(\"ALooper_pollOnce\");\n"
        "            while (!atomic_load(&g_na_stop)) {\n"
        "                if (poll_once) poll_once(25, NULL, NULL, NULL);\n"
        "                else usleep(25000);\n"
        "                if (tl_jni_pending()) tl_jni_clear();\n"
        "            }\n"
        "            cbs = cur_cb_va ? (uint32_t *)tl_a32_host(cur_cb_va) : NULL;\n"
        "            if (cbs && cbs[6]) tl_a32_call(cbs[6], na32_va, 0, 0, 0);\n"
        "            if (cbs && cbs[3]) tl_a32_call(cbs[3], na32_va, 0, 0, 0);\n"
        "            if (cbs && cbs[10]) tl_a32_call(cbs[10], na32_va, win_h, 0, 0);\n"
        "            if (cbs && cbs[12]) tl_a32_call(cbs[12], na32_va, iq_h, 0, 0);\n"
        "            if (cbs && cbs[4]) tl_a32_call(cbs[4], na32_va, 0, 0, 0);\n"
        "            if (cbs && cbs[5]) tl_a32_call(cbs[5], na32_va, 0, 0, 0);\n"
        "            atomic_store(&g_na_ready, false);\n"
        "            return NULL;\n"
        "        }\n"
        "    }"
    )
    if s8_old not in txt:
        raise RuntimeError("husk-tl-nativeactivity.c a32 ui_main anchor missing")
    return txt.replace(s8_old, s8_new, 1)


def patch_arm32_h(txt: str) -> str:
    anchor = "void tl_a32_reset(void);                                 /* drop the guest map so another APK can load */"
    if anchor not in txt:
        raise RuntimeError("husk-tl-arm32.h anchor missing")
    return txt.replace(
        anchor,
        anchor + "\nvoid tl_a32_release_memory(void);\nbool tl_a32_used_jit(void);",
        1,
    )


def patch_arm32_c(txt: str) -> str:
    s1_old = '#include "husk-tl-arm32.h"'
    s1_new = (
        '#include "husk-tl-arm32.h"\n'
        '#include "gal_dynarmic_bridge.h"\n'
        '#include <errno.h>\n'
        '#include <sched.h>\n'
        '#include <time.h>'
    )
    if s1_old not in txt:
        raise RuntimeError("husk-tl-arm32.c include anchor missing")
    txt = txt.replace(s1_old, s1_new, 1)

    s2_old = "static int Gnhand = 1;"
    s2_new = (
        "static int Gnhand = 1;\n"
        "static bool Gused_jit = false;\n"
        "static uint32_t Gfb_va = 0;\n"
        "static size_t Gfb_cap = 0;\n"
        "static void *Gfb_host_bits = NULL;\n"
        "static size_t Gfb_bytes = 0;\n"
        "static uint32_t Giq_cb_va = 0;\n"
        "static uint32_t Giq_data_va = 0;\n"
        "static uint32_t Gaa_cb_va = 0;\n"
        "static uint32_t Gaa_ud_va = 0;\n"
        "static uint32_t Gaa_pcm_va = 0;\n"
        "static size_t Gaa_pcm_cap = 0;\n"
        "static int32_t Gaa_fmt = 1;\n"
        "static int32_t Gaa_ch = 2;\n"
        "static int GnHptr_ev = 0;\n"
        "bool tl_a32_used_jit(void) { return Gused_jit; }"
    )
    if s2_old not in txt:
        raise RuntimeError("husk-tl-arm32.c Gnhand anchor missing")
    txt = txt.replace(s2_old, s2_new, 1)

    s3_old = (
        "uint32_t tl_a32_intern_host(void *p)\n"
        "{\n"
        "    if (!p) return 0;\n"
        "    for (int i = 1; i < nHptr; i++) if (Hptr[i] == p) return (uint32_t)i;\n"
        "    if (nHptr >= 512) return 0;\n"
        "    int i = nHptr++;\n"
        "    Hptr[i] = p;\n"
        "    return (uint32_t)i;\n"
        "}"
    )
    s3_new = (
        "uint32_t tl_a32_intern_host(void *p)\n"
        "{\n"
        "    if (!p) return 0;\n"
        "    for (int i = 1; i < nHptr; i++) if (Hptr[i] == p) return (uint32_t)i;\n"
        "    if (nHptr >= 384) return 0;\n"
        "    int i = nHptr++;\n"
        "    Hptr[i] = p;\n"
        "    return (uint32_t)i;\n"
        "}\n"
        "static uint32_t intern_event_host(void *p)\n"
        "{\n"
        "    if (!p) return 0;\n"
        "    int slot = 384 + (GnHptr_ev++ & 127);\n"
        "    Hptr[slot] = p;\n"
        "    return (uint32_t)slot;\n"
        "}"
    )
    if s3_old not in txt:
        raise RuntimeError("husk-tl-arm32.c intern_host anchor missing")
    txt = txt.replace(s3_old, s3_new, 1)

    s4_old = (
        "void tl_a32_reset(void)\n"
        "{\n"
        "    Gheap = GHEAP;\n"
        "    Gused = false;\n"
        "    Gnhand = 1;\n"
        "    nM = 0;\n"
        "    nHptr = 1;\n"
        "    memset(Ghand, 0, sizeof(Ghand));\n"
        "    memset(Hptr, 0, sizeof(Hptr));\n"
        "    memset(&CPU, 0, sizeof(CPU));\n"
        "    Gunk = 0; ITn = 0;\n"
        "}"
    )
    s4_new = (
        "void tl_a32_reset(void)\n"
        "{\n"
        "    gal_dynarmic_invalidate_cache();\n"
        "    Gheap = GHEAP;\n"
        "    Gused = false;\n"
        "    Gused_jit = false;\n"
        "    Gnhand = 1;\n"
        "    nM = 0;\n"
        "    nHptr = 1;\n"
        "    GnHptr_ev = 0;\n"
        "    Gfb_va = 0; Gfb_cap = 0; Gfb_host_bits = NULL; Gfb_bytes = 0;\n"
        "    Giq_cb_va = 0; Giq_data_va = 0;\n"
        "    Gaa_cb_va = 0; Gaa_ud_va = 0; Gaa_pcm_va = 0; Gaa_pcm_cap = 0; Gaa_fmt = 1; Gaa_ch = 2;\n"
        "    memset(Ghand, 0, sizeof(Ghand));\n"
        "    memset(Hptr, 0, sizeof(Hptr));\n"
        "    memset(&CPU, 0, sizeof(CPU));\n"
        "    Gunk = 0; ITn = 0;\n"
        "}\n"
        "void tl_a32_release_memory(void)\n"
        "{\n"
        "    gal_dynarmic_release();\n"
        "    tl_a32_reset();\n"
        "    if (Gmem) {\n"
        "        free(Gmem);\n"
        "        Gmem = NULL;\n"
        "    }\n"
        "    Gcap = 0;\n"
        "    Gnimp = 0;\n"
        "    memset(Gimp_fn, 0, sizeof(Gimp_fn));\n"
        "    memset(Gimp_name, 0, sizeof(Gimp_name));\n"
        "}"
    )
    if s4_old not in txt:
        raise RuntimeError("husk-tl-arm32.c reset anchor missing")
    txt = txt.replace(s4_old, s4_new, 1)

    ndk_wrappers = """
static uint32_t load32(uint32_t a);

typedef struct {
    int32_t width, height, stride, format;
    void *bits;
    uint32_t reserved[6];
} a32_host_nwbuf;

static uint32_t wrap_nw_get_width(uint32_t w, uint32_t a, uint32_t b, uint32_t c)
{
    (void)a; (void)b; (void)c;
    int32_t (*fn)(void *) = tl_bionic_find("ANativeWindow_getWidth");
    return fn ? (uint32_t)fn(tl_a32_hostptr(w)) : 0;
}
static uint32_t wrap_nw_get_height(uint32_t w, uint32_t a, uint32_t b, uint32_t c)
{
    (void)a; (void)b; (void)c;
    int32_t (*fn)(void *) = tl_bionic_find("ANativeWindow_getHeight");
    return fn ? (uint32_t)fn(tl_a32_hostptr(w)) : 0;
}
static uint32_t wrap_nw_set_geo(uint32_t w, uint32_t width, uint32_t height, uint32_t format)
{
    int32_t (*fn)(void *, int32_t, int32_t, int32_t) = tl_bionic_find("ANativeWindow_setBuffersGeometry");
    return fn ? (uint32_t)fn(tl_a32_hostptr(w), (int32_t)width, (int32_t)height, (int32_t)format) : (uint32_t)-22;
}
static uint32_t wrap_nw_lock(uint32_t w, uint32_t out32_va, uint32_t dirty_va, uint32_t a)
{
    (void)dirty_va; (void)a;
    int (*fn)(void *, a32_host_nwbuf *, void *) = tl_bionic_find("ANativeWindow_lock");
    void *win = tl_a32_hostptr(w);
    uint8_t *dst32 = host(out32_va);
    if (!fn || !win || !dst32) return (uint32_t)-22;
    a32_host_nwbuf hb;
    memset(&hb, 0, sizeof(hb));
    int rc = fn(win, &hb, NULL);
    if (rc != 0 || !hb.bits || hb.stride <= 0 || hb.height <= 0 || hb.width > 2048 || hb.height > 2048) {
        return rc != 0 ? (uint32_t)rc : (uint32_t)-22;
    }
    size_t need = (size_t)hb.stride * (size_t)hb.height * 4u;
    if (!Gfb_va || Gfb_cap < need) {
        uint32_t nva = halloc((uint32_t)need);
        if (!nva) return (uint32_t)-12;
        Gfb_va = nva;
        Gfb_cap = need;
    }
    Gfb_host_bits = hb.bits;
    Gfb_bytes = need;
    int32_t out[11];
    memset(out, 0, sizeof(out));
    out[0] = hb.width;
    out[1] = hb.height;
    out[2] = hb.stride;
    out[3] = hb.format;
    out[4] = (int32_t)Gfb_va;
    if ((size_t)(dst32 - Gmem) + sizeof(out) <= Gcap) memcpy(dst32, out, sizeof(out));
    return 0;
}
static uint32_t wrap_nw_unlock(uint32_t w, uint32_t a, uint32_t b, uint32_t c)
{
    (void)a; (void)b; (void)c;
    int (*fn)(void *) = tl_bionic_find("ANativeWindow_unlockAndPost");
    void *win = tl_a32_hostptr(w);
    if (!fn || !win) return (uint32_t)-22;
    uint8_t *src = host(Gfb_va);
    if (src && Gfb_host_bits && Gfb_bytes > 0) memcpy(Gfb_host_bits, src, Gfb_bytes);
    return (uint32_t)fn(win);
}
static uint32_t wrap_looper_for_thread(uint32_t a, uint32_t b, uint32_t c, uint32_t d)
{
    (void)a; (void)b; (void)c; (void)d;
    void *(*fn)(void) = tl_bionic_find("ALooper_forThread");
    void *l = fn ? fn() : NULL;
    return tl_a32_intern_host(l);
}
static uint32_t wrap_looper_poll_once(uint32_t timeout, uint32_t out_fd, uint32_t out_ev, uint32_t out_data)
{
    int (*poll)(int, int *, int *, void **) = tl_bionic_find("ALooper_pollOnce");
    int fd = 0, ev = 0; void *data = NULL;
    int r = poll ? poll((int)timeout, &fd, &ev, &data) : -1;
    uint32_t *a = (uint32_t *)host(out_fd); if (a) *a = (uint32_t)fd;
    uint32_t *b = (uint32_t *)host(out_ev); if (b) *b = (uint32_t)ev;
    uint32_t *c = (uint32_t *)host(out_data); if (c) *c = (uint32_t)(uintptr_t)data;
    return (uint32_t)r;
}
static int a32_iq_looper_cb(int fd, int events, void *data)
{
    (void)data;
    if (!Giq_cb_va || !Gmem) return 1;
    return tl_a32_call(Giq_cb_va, (uint32_t)fd, (uint32_t)events, Giq_data_va, 0);
}
static uint32_t wrap_iq_attach(uint32_t q_h, uint32_t l_h, uint32_t ident, uint32_t cb_va)
{
    void (*fn)(void *, void *, int, void *, void *) = tl_bionic_find("AInputQueue_attachLooper");
    void *q = tl_a32_hostptr(q_h);
    void *l = tl_a32_hostptr(l_h);
    uint32_t data_va = load32(CPU.r[R_SP]);
    Giq_cb_va = cb_va;
    Giq_data_va = data_va;
    if (fn && q && l) fn(q, l, (int)ident, cb_va ? (void *)a32_iq_looper_cb : NULL, NULL);
    return 0;
}
static uint32_t wrap_iq_detach(uint32_t q_h, uint32_t a, uint32_t b, uint32_t c)
{
    (void)a; (void)b; (void)c;
    void (*fn)(void *) = tl_bionic_find("AInputQueue_detachLooper");
    void *q = tl_a32_hostptr(q_h);
    Giq_cb_va = 0; Giq_data_va = 0;
    if (fn && q) fn(q);
    return 0;
}
static uint32_t wrap_iq_has_events(uint32_t q_h, uint32_t a, uint32_t b, uint32_t c)
{
    (void)a; (void)b; (void)c;
    int (*fn)(void *) = tl_bionic_find("AInputQueue_hasEvents");
    return fn ? (uint32_t)fn(tl_a32_hostptr(q_h)) : 0;
}
static uint32_t wrap_iq_get_event(uint32_t q_h, uint32_t out_ev_va, uint32_t a, uint32_t b)
{
    (void)a; (void)b;
    int (*fn)(void *, void **) = tl_bionic_find("AInputQueue_getEvent");
    void *q = tl_a32_hostptr(q_h);
    void *ev = NULL;
    int r = (fn && q) ? fn(q, &ev) : -1;
    uint32_t *out = (uint32_t *)host(out_ev_va);
    if (out) *out = (r >= 0 && ev) ? intern_event_host(ev) : 0;
    return (uint32_t)r;
}
static uint32_t wrap_iq_pre_dispatch(uint32_t q_h, uint32_t ev_h, uint32_t a, uint32_t b)
{
    (void)a; (void)b;
    int (*fn)(void *, void *) = tl_bionic_find("AInputQueue_preDispatchEvent");
    return fn ? (uint32_t)fn(tl_a32_hostptr(q_h), tl_a32_hostptr(ev_h)) : 0;
}
static uint32_t wrap_iq_finish_event(uint32_t q_h, uint32_t ev_h, uint32_t handled, uint32_t a)
{
    (void)a;
    void (*fn)(void *, void *, int) = tl_bionic_find("AInputQueue_finishEvent");
    if (fn) fn(tl_a32_hostptr(q_h), tl_a32_hostptr(ev_h), (int)handled);
    return 0;
}
static uint32_t wrap_input_get_type(uint32_t ev_h, uint32_t a, uint32_t b, uint32_t c)
{
    (void)a; (void)b; (void)c;
    int32_t (*fn)(const void *) = tl_bionic_find("AInputEvent_getType");
    return fn ? (uint32_t)fn(tl_a32_hostptr(ev_h)) : 0;
}
static uint32_t wrap_motion_get_action(uint32_t ev_h, uint32_t a, uint32_t b, uint32_t c)
{
    (void)a; (void)b; (void)c;
    int32_t (*fn)(const void *) = tl_bionic_find("AMotionEvent_getAction");
    return fn ? (uint32_t)fn(tl_a32_hostptr(ev_h)) : 0;
}
static uint32_t wrap_motion_get_x(uint32_t ev_h, uint32_t idx, uint32_t a, uint32_t b)
{
    (void)a; (void)b;
    float (*fn)(const void *, size_t) = tl_bionic_find("AMotionEvent_getX");
    float v = fn ? fn(tl_a32_hostptr(ev_h), (size_t)idx) : 0.0f;
    uint32_t bits = 0;
    memcpy(&bits, &v, 4);
    memcpy(&CPU.d[0], &bits, 4);
    return bits;
}
static uint32_t wrap_motion_get_y(uint32_t ev_h, uint32_t idx, uint32_t a, uint32_t b)
{
    (void)a; (void)b;
    float (*fn)(const void *, size_t) = tl_bionic_find("AMotionEvent_getY");
    float v = fn ? fn(tl_a32_hostptr(ev_h), (size_t)idx) : 0.0f;
    uint32_t bits = 0;
    memcpy(&bits, &v, 4);
    memcpy(&CPU.d[0], &bits, 4);
    return bits;
}
static int a32_aaudio_cb(void *stream, void *ud, void *audioData, int32_t numFrames)
{
    (void)ud;
    if (!Gaa_cb_va || !Gmem || !Gaa_pcm_va || !audioData || numFrames <= 0) return 1;
    size_t ch = (size_t)(Gaa_ch > 0 ? Gaa_ch : 2);
    size_t sample_sz = (Gaa_fmt == 2) ? 4u : 2u;
    size_t bps = ch * sample_sz;
    if (bps == 0) return 1;
    int32_t max_f = (int32_t)(Gaa_pcm_cap / bps);
    if (max_f <= 0) return 1;
    int32_t f = numFrames > max_f ? max_f : numFrames;
    int32_t res = tl_a32_call(Gaa_cb_va, tl_a32_intern_host(stream), Gaa_ud_va, Gaa_pcm_va, (uint32_t)f);
    const uint8_t *pcm = host(Gaa_pcm_va);
    if (pcm) {
        size_t copy_bytes = (size_t)f * bps;
        memcpy(audioData, pcm, copy_bytes);
        if (numFrames > f) {
            memset((uint8_t *)audioData + copy_bytes, 0, (size_t)(numFrames - f) * bps);
        }
    }
    return res;
}
static uint32_t wrap_aa_create_builder(uint32_t out_va, uint32_t a, uint32_t b, uint32_t c)
{
    (void)a; (void)b; (void)c;
    int32_t (*fn)(void **) = tl_bionic_find("AAudio_createStreamBuilder");
    void *builder = NULL;
    int32_t r = fn ? fn(&builder) : -1;
    uint32_t *out = (uint32_t *)host(out_va);
    if (out) *out = (r == 0 && builder) ? tl_a32_intern_host(builder) : 0;
    return (uint32_t)r;
}
static uint32_t wrap_aa_delete_builder(uint32_t b_h, uint32_t a, uint32_t b, uint32_t c)
{
    (void)a; (void)b; (void)c;
    int32_t (*fn)(void *) = tl_bionic_find("AAudioStreamBuilder_delete");
    return fn ? (uint32_t)fn(tl_a32_hostptr(b_h)) : 0;
}
static uint32_t wrap_aa_set_fmt(uint32_t b_h, uint32_t fmt, uint32_t a, uint32_t b)
{
    (void)a; (void)b;
    void (*fn)(void *, int32_t) = tl_bionic_find("AAudioStreamBuilder_setFormat");
    Gaa_fmt = (int32_t)fmt;
    if (fn) fn(tl_a32_hostptr(b_h), (int32_t)fmt);
    return 0;
}
static uint32_t wrap_aa_set_rate(uint32_t b_h, uint32_t sr, uint32_t a, uint32_t b)
{
    (void)a; (void)b;
    void (*fn)(void *, int32_t) = tl_bionic_find("AAudioStreamBuilder_setSampleRate");
    if (fn) fn(tl_a32_hostptr(b_h), (int32_t)sr);
    return 0;
}
static uint32_t wrap_aa_set_ch(uint32_t b_h, uint32_t ch, uint32_t a, uint32_t b)
{
    (void)a; (void)b;
    void (*fn)(void *, int32_t) = tl_bionic_find("AAudioStreamBuilder_setChannelCount");
    Gaa_ch = (int32_t)ch;
    if (fn) fn(tl_a32_hostptr(b_h), (int32_t)ch);
    return 0;
}
static uint32_t wrap_aa_set_cb(uint32_t b_h, uint32_t cb_va, uint32_t ud_va, uint32_t a)
{
    (void)a;
    void (*fn)(void *, void *, void *) = tl_bionic_find("AAudioStreamBuilder_setDataCallback");
    Gaa_cb_va = cb_va;
    Gaa_ud_va = ud_va;
    if (fn) fn(tl_a32_hostptr(b_h), cb_va ? (void *)a32_aaudio_cb : NULL, NULL);
    return 0;
}
static uint32_t wrap_aa_open_stream(uint32_t b_h, uint32_t out_va, uint32_t a, uint32_t b)
{
    (void)a; (void)b;
    if (!Gaa_pcm_va) {
        Gaa_pcm_va = halloc(65536u);
        Gaa_pcm_cap = Gaa_pcm_va ? 65536u : 0;
    }
    int32_t (*fn)(void *, void **) = tl_bionic_find("AAudioStreamBuilder_openStream");
    void *st = NULL;
    int32_t r = fn ? fn(tl_a32_hostptr(b_h), &st) : -1;
    uint32_t *out = (uint32_t *)host(out_va);
    if (out) *out = (r == 0 && st) ? tl_a32_intern_host(st) : 0;
    return (uint32_t)r;
}
static uint32_t wrap_aa_start(uint32_t st_h, uint32_t a, uint32_t b, uint32_t c)
{
    (void)a; (void)b; (void)c;
    int32_t (*fn)(void *) = tl_bionic_find("AAudioStream_requestStart");
    return fn ? (uint32_t)fn(tl_a32_hostptr(st_h)) : (uint32_t)-1;
}
static uint32_t wrap_aa_stop(uint32_t st_h, uint32_t a, uint32_t b, uint32_t c)
{
    (void)a; (void)b; (void)c;
    int32_t (*fn)(void *) = tl_bionic_find("AAudioStream_requestStop");
    void *st = tl_a32_hostptr(st_h);
    if (!fn || !st) return 0;
    int depth = Gdepth;
    Gdepth = 0;
    pthread_mutex_unlock(&Glk);
    int32_t r = fn(st);
    pthread_mutex_lock(&Glk);
    Gdepth = depth;
    return (uint32_t)r;
}
static uint32_t wrap_aa_close(uint32_t st_h, uint32_t a, uint32_t b, uint32_t c)
{
    (void)a; (void)b; (void)c;
    int32_t (*fn)(void *) = tl_bionic_find("AAudioStream_close");
    void *st = tl_a32_hostptr(st_h);
    if (!fn || !st) return 0;
    Gaa_cb_va = 0;
    Gaa_ud_va = 0;
    int depth = Gdepth;
    Gdepth = 0;
    pthread_mutex_unlock(&Glk);
    int32_t r = fn(st);
    pthread_mutex_lock(&Glk);
    Gdepth = depth;
    return (uint32_t)r;
}
static uint32_t wrap_getpid(uint32_t a, uint32_t b, uint32_t c, uint32_t d)
{
    (void)a; (void)b; (void)c; (void)d;
    return (uint32_t)getpid();
}
static uint32_t wrap_usleep(uint32_t usec, uint32_t a, uint32_t b, uint32_t c)
{
    (void)a; (void)b; (void)c;
    if (usec > 500000u) usec = 500000u;
    return (uint32_t)usleep(usec);
}
static uint32_t wrap_clock_gettime(uint32_t clk, uint32_t tp32_va, uint32_t a, uint32_t b)
{
    (void)a; (void)b;
    struct timespec ts;
    memset(&ts, 0, sizeof(ts));
    int rc = clock_gettime(clk == 1 ? CLOCK_MONOTONIC : CLOCK_REALTIME, &ts);
    int32_t *tp = (int32_t *)host(tp32_va);
    if (rc == 0 && tp && (size_t)((uint8_t *)tp - Gmem) + 8 <= Gcap) {
        tp[0] = (int32_t)ts.tv_sec;
        tp[1] = (int32_t)ts.tv_nsec;
    }
    return (uint32_t)rc;
}
"""
    s5_old = "static void seed_imports(void)\n{"
    s5_new = ndk_wrappers + "\nstatic void seed_imports(void)\n{"
    if s5_old not in txt:
        raise RuntimeError("husk-tl-arm32.c seed_imports anchor missing")
    txt = txt.replace(s5_old, s5_new, 1)

    s6_old = '    intern_imp("ALooper_addFd", (void *)(uintptr_t)wrap_looper_addfd, 0);'
    s6_new = (
        '    intern_imp("ALooper_addFd", (void *)(uintptr_t)wrap_looper_addfd, 0);\n'
        '    intern_imp("ALooper_forThread", (void *)(uintptr_t)wrap_looper_for_thread, 0);\n'
        '    intern_imp("ALooper_pollOnce", (void *)(uintptr_t)wrap_looper_poll_once, 0);\n'
        '    intern_imp("ANativeWindow_getWidth", (void *)(uintptr_t)wrap_nw_get_width, 0);\n'
        '    intern_imp("ANativeWindow_getHeight", (void *)(uintptr_t)wrap_nw_get_height, 0);\n'
        '    intern_imp("ANativeWindow_setBuffersGeometry", (void *)(uintptr_t)wrap_nw_set_geo, 0);\n'
        '    intern_imp("ANativeWindow_lock", (void *)(uintptr_t)wrap_nw_lock, 0);\n'
        '    intern_imp("ANativeWindow_unlockAndPost", (void *)(uintptr_t)wrap_nw_unlock, 0);\n'
        '    intern_imp("AInputQueue_attachLooper", (void *)(uintptr_t)wrap_iq_attach, 0);\n'
        '    intern_imp("AInputQueue_detachLooper", (void *)(uintptr_t)wrap_iq_detach, 0);\n'
        '    intern_imp("AInputQueue_hasEvents", (void *)(uintptr_t)wrap_iq_has_events, 0);\n'
        '    intern_imp("AInputQueue_getEvent", (void *)(uintptr_t)wrap_iq_get_event, 0);\n'
        '    intern_imp("AInputQueue_preDispatchEvent", (void *)(uintptr_t)wrap_iq_pre_dispatch, 0);\n'
        '    intern_imp("AInputQueue_finishEvent", (void *)(uintptr_t)wrap_iq_finish_event, 0);\n'
        '    intern_imp("AInputEvent_getType", (void *)(uintptr_t)wrap_input_get_type, 0);\n'
        '    intern_imp("AMotionEvent_getAction", (void *)(uintptr_t)wrap_motion_get_action, 0);\n'
        '    intern_imp("AMotionEvent_getX", (void *)(uintptr_t)wrap_motion_get_x, 0);\n'
        '    intern_imp("AMotionEvent_getY", (void *)(uintptr_t)wrap_motion_get_y, 0);\n'
        '    intern_imp("AAudio_createStreamBuilder", (void *)(uintptr_t)wrap_aa_create_builder, 0);\n'
        '    intern_imp("AAudioStreamBuilder_delete", (void *)(uintptr_t)wrap_aa_delete_builder, 0);\n'
        '    intern_imp("AAudioStreamBuilder_setFormat", (void *)(uintptr_t)wrap_aa_set_fmt, 0);\n'
        '    intern_imp("AAudioStreamBuilder_setSampleRate", (void *)(uintptr_t)wrap_aa_set_rate, 0);\n'
        '    intern_imp("AAudioStreamBuilder_setChannelCount", (void *)(uintptr_t)wrap_aa_set_ch, 0);\n'
        '    intern_imp("AAudioStreamBuilder_setDataCallback", (void *)(uintptr_t)wrap_aa_set_cb, 0);\n'
        '    intern_imp("AAudioStreamBuilder_openStream", (void *)(uintptr_t)wrap_aa_open_stream, 0);\n'
        '    intern_imp("AAudioStream_requestStart", (void *)(uintptr_t)wrap_aa_start, 0);\n'
        '    intern_imp("AAudioStream_requestStop", (void *)(uintptr_t)wrap_aa_stop, 0);\n'
        '    intern_imp("AAudioStream_close", (void *)(uintptr_t)wrap_aa_close, 0);\n'
        '    intern_imp("getpid", (void *)(uintptr_t)wrap_getpid, 0);\n'
        '    intern_imp("usleep", (void *)(uintptr_t)wrap_usleep, 0);\n'
        '    intern_imp("clock_gettime", (void *)(uintptr_t)wrap_clock_gettime, 0);'
    )
    if s6_old not in txt:
        raise RuntimeError("husk-tl-arm32.c seed_imports addfd anchor missing")
    txt = txt.replace(s6_old, s6_new, 1)

    s7_old = (
        "        uint32_t vmfn = IMP_BASE + 199u * IMP_SLOT;\n"
        "        uint32_t *ve = (uint32_t *)host(vvt + 4 * 6); /* GetEnv is index 6 on JavaVM */\n"
        "        if (ve) *ve = vmfn;\n"
        "    }"
    )
    s7_new = (
        "        uint32_t vmfn = IMP_BASE + 199u * IMP_SLOT;\n"
        "        uint32_t *ve = (uint32_t *)host(vvt + 4 * 6); /* GetEnv is index 6 on JavaVM */\n"
        "        if (ve) *ve = vmfn;\n"
        "        for (int i = 0; i < 456; i++) {\n"
        "            uint32_t *st = (uint32_t *)host(IMP_BASE + (uint32_t)i * IMP_SLOT);\n"
        "            if (st) {\n"
        "                st[0] = 0xEF800000u | (uint32_t)i;\n"
        "                st[1] = 0xE12FFF1Eu;\n"
        "            }\n"
        "        }\n"
        "        uint32_t *sent = (uint32_t *)host(SENTINEL);\n"
        "        if (sent) {\n"
        "            sent[0] = 0xEF8FFFFFu;\n"
        "            sent[1] = 0xE12FFF1Eu;\n"
        "        }\n"
        "    }"
    )
    if s7_old not in txt:
        raise RuntimeError("husk-tl-arm32.c tl_a32_map stub anchor missing")
    txt = txt.replace(s7_old, s7_new, 1)

    s7b_old = (
        "    /* bx / blx reg */\n"
        "    if ((insn & 0x0FFFFFF0u) == 0x012FFF10u) {"
    )
    s7b_new = (
        "    /* bx / blx reg (mask bit 5 = 0x20 so both BX 0x012FFF1x and BLX 0x012FFF3x match) */\n"
        "    if ((insn & 0x0FFFFFD0u) == 0x012FFF10u) {"
    )
    if s7b_old not in txt:
        raise RuntimeError("husk-tl-arm32.c bx/blx reg anchor missing")
    txt = txt.replace(s7b_old, s7b_new, 1)

    s8_old = (
        "    /* svc: Linux syscalls are not implemented; counting them as success reset the\n"
        "     * stuck-insn abort and left constructors spinning for minutes. */\n"
        "    if ((insn & 0x0F000000u) == 0x0F000000u) {\n"
        "        if (++Gunk < 8) tl_log_line(\"a32: svc #%u\", insn & 0xFFFFFFu);\n"
        "        if (Gunk > 32) { CPU.r[R_PC] = SENTINEL; return 0; }\n"
        "        return 1;\n"
        "    }"
    )
    s8_new = (
        "    if ((insn & 0x0F000000u) == 0x0F000000u) {\n"
        "        uint32_t imm = insn & 0xFFFFFFu;\n"
        "        if (imm >= 0x800000u && imm < 0x800000u + MAX_IMP) {\n"
        "            do_import((int)(imm - 0x800000u));\n"
        "            return 1;\n"
        "        }\n"
        "        if (imm == 0x8FFFFFu) { CPU.r[R_PC] = SENTINEL; return 0; }\n"
        "        if (imm == 0u) {\n"
        "            bool tl_a32_handle_linux_svc(uint32_t regs[16], uint32_t *cpsr);\n"
        "            if (!tl_a32_handle_linux_svc(CPU.r, &CPU.cpsr)) { CPU.r[R_PC] = SENTINEL; return 0; }\n"
        "            return 1;\n"
        "        }\n"
        "        if (++Gunk < 8) tl_log_line(\"a32: svc #%u\", imm);\n"
        "        if (Gunk > 32) { CPU.r[R_PC] = SENTINEL; return 0; }\n"
        "        return 1;\n"
        "    }"
    )
    if s8_old not in txt:
        raise RuntimeError("husk-tl-arm32.c exec_arm svc anchor missing")
    txt = txt.replace(s8_old, s8_new, 1)

    s9_old = '    if ((h & 0xFF00) == 0xDF00) { tl_log_line("a32: thumb svc #%u", h & 0xFF); return 1; }'
    s9_new = (
        "    if ((h & 0xFF00) == 0xDF00) {\n"
        "        if ((h & 0xFFu) == 0u) {\n"
        "            bool tl_a32_handle_linux_svc(uint32_t regs[16], uint32_t *cpsr);\n"
        "            if (!tl_a32_handle_linux_svc(CPU.r, &CPU.cpsr)) { CPU.r[R_PC] = SENTINEL; return 0; }\n"
        "            return 1;\n"
        "        }\n"
        "        tl_log_line(\"a32: thumb svc #%u\", h & 0xFF); return 1;\n"
        "    }"
    )
    if s9_old not in txt:
        raise RuntimeError("husk-tl-arm32.c exec_thumb svc anchor missing")
    txt = txt.replace(s9_old, s9_new, 1)

    s9b_old = "    /* data processing */\n    if ((insn & 0x0C000000u) == 0) {"
    s9b_new = (
        "    /* movw / movt (must precede generic data processing which masks 0x0C000000 == 0) */\n"
        "    if ((insn & 0x0FF00000u) == 0x03000000u || (insn & 0x0FF00000u) == 0x03400000u) {\n"
        "        int rd = (insn >> 12) & 15;\n"
        "        uint32_t imm = (insn & 0xFFF) | ((insn >> 4) & 0xF000);\n"
        "        if ((insn & 0x0FF00000u) == 0x03400000u) CPU.r[rd] = (CPU.r[rd] & 0xFFFF) | (imm << 16);\n"
        "        else CPU.r[rd] = imm;\n"
        "        return 1;\n"
        "    }\n"
        "    /* data processing */\n"
        "    if ((insn & 0x0C000000u) == 0) {"
    )
    if s9b_old not in txt:
        raise RuntimeError("husk-tl-arm32.c movw/movt order anchor missing")
    txt = txt.replace(s9b_old, s9b_new, 1)

    dyn_bridge = """
bool tl_a32_handle_linux_svc(uint32_t regs[16], uint32_t *cpsr)
{
    (void)cpsr;
    uint32_t nr = regs[7];
    switch (nr) {
    case 1:   /* exit */
    case 248: /* exit_group */
        regs[15] = SENTINEL;
        return false;
    case 3: { /* read(fd, buf, count) */
        uint8_t *p = host(regs[1]);
        size_t cnt = regs[2];
        if (!p || (size_t)(p - Gmem) + cnt > Gcap) { regs[0] = (uint32_t)-14; return true; }
        ssize_t n = read((int)regs[0], p, cnt);
        regs[0] = n < 0 ? (uint32_t)-tl_errno_to_guest(errno) : (uint32_t)n;
        return true;
    }
    case 4: { /* write(fd, buf, count) */
        const uint8_t *p = host(regs[1]);
        size_t cnt = regs[2];
        if (!p || (size_t)(p - Gmem) + cnt > Gcap) { regs[0] = (uint32_t)-14; return true; }
        if ((int)regs[0] == 1 || (int)regs[0] == 2) {
            tl_log_line("a32-io: %.*s", (int)(cnt > 240 ? 240 : cnt), (const char *)p);
            regs[0] = (uint32_t)cnt;
            return true;
        }
        ssize_t n = write((int)regs[0], p, cnt);
        regs[0] = n < 0 ? (uint32_t)-tl_errno_to_guest(errno) : (uint32_t)n;
        return true;
    }
    case 20:  /* __NR_getpid */
        regs[0] = (uint32_t)getpid();
        return true;
    case 45:  /* brk */
        regs[0] = Gheap;
        return true;
    case 158: /* sched_yield */
        sched_yield();
        regs[0] = 0;
        return true;
    case 162: { /* nanosleep */
        const int32_t *req = (const int32_t *)host(regs[0]);
        if (req && (size_t)((const uint8_t *)req - Gmem) + 8 <= Gcap && req[0] >= 0 && req[1] >= 0) {
            struct timespec ts = { req[0] > 1 ? 1 : req[0], req[1] };
            nanosleep(&ts, NULL);
        }
        regs[0] = 0;
        return true;
    }
    case 192: { /* mmap2 anonymous */
        uint32_t len = regs[1];
        uint32_t flags = regs[3];
        if ((flags & 0x20u) && len > 0) {
            uint32_t p = halloc(len);
            regs[0] = p ? p : (uint32_t)-12;
        } else {
            regs[0] = (uint32_t)-38;
        }
        return true;
    }
    case 224: /* __NR_gettid */
        regs[0] = (uint32_t)((uintptr_t)pthread_self() & 0x7FFFFFFFu);
        return true;
    case 240: /* futex */
        regs[0] = 0;
        return true;
    case 263: { /* clock_gettime(clk_id, tp32) */
        struct timespec ts;
        memset(&ts, 0, sizeof(ts));
        clock_gettime(regs[0] == 1 ? CLOCK_MONOTONIC : CLOCK_REALTIME, &ts);
        int32_t *tp = (int32_t *)host(regs[1]);
        if (tp && (size_t)((uint8_t *)tp - Gmem) + 8 <= Gcap) {
            tp[0] = (int32_t)ts.tv_sec;
            tp[1] = (int32_t)ts.tv_nsec;
            regs[0] = 0;
        } else {
            regs[0] = (uint32_t)-14;
        }
        return true;
    }
    default:
        regs[0] = (uint32_t)-38; /* -ENOSYS */
        return true;
    }
}

static void a32_dyn_import_cb(void *ctx, int idx, uint32_t regs[16], uint32_t *cpsr)
{
    (void)ctx;
    memcpy(CPU.r, regs, sizeof(CPU.r));
    CPU.cpsr = *cpsr;
    do_import(idx);
    memcpy(regs, CPU.r, sizeof(CPU.r));
    *cpsr = CPU.cpsr;
}

static bool a32_dyn_svc_cb(void *ctx, uint32_t regs[16], uint32_t *cpsr)
{
    (void)ctx;
    memcpy(CPU.r, regs, sizeof(CPU.r));
    CPU.cpsr = *cpsr;
    bool keep = tl_a32_handle_linux_svc(CPU.r, &CPU.cpsr);
    memcpy(regs, CPU.r, sizeof(CPU.r));
    *cpsr = CPU.cpsr;
    return keep;
}

static bool a32_dyn_fallback_cb(void *ctx, uint32_t pc, size_t count,
                                uint32_t regs[16], uint32_t *cpsr,
                                uint32_t *fpscr, uint64_t d[16])
{
    (void)ctx;
    memcpy(CPU.r, regs, sizeof(CPU.r));
    CPU.r[R_PC] = pc;
    CPU.cpsr = *cpsr;
    CPU.fpscr = *fpscr;
    memcpy(CPU.d, d, sizeof(CPU.d));
    bool ok = true;
    for (size_t i = 0; i < count; i++) {
        if (!exec_one() || CPU.r[R_PC] == SENTINEL) {
            ok = false;
            break;
        }
    }
    memcpy(regs, CPU.r, sizeof(CPU.r));
    *cpsr = CPU.cpsr;
    *fpscr = CPU.fpscr;
    memcpy(d, CPU.d, sizeof(CPU.d));
    return ok;
}
"""
    s10_old = (
        "static int32_t a32_call_inner(uint32_t pc, uint32_t r0, uint32_t r1, uint32_t r2, uint32_t r3)\n"
        "{\n"
        "    uint32_t save[16]; uint32_t cpsr = CPU.cpsr;\n"
        "    uint32_t sp = CPU.r[R_SP];\n"
        "    memcpy(save, CPU.r, sizeof(save));\n"
        "    memset(CPU.r, 0, sizeof(CPU.r));\n"
        "    CPU.r[0] = r0; CPU.r[1] = r1; CPU.r[2] = r2; CPU.r[3] = r3;\n"
        "    CPU.r[R_SP] = (sp >= GHEAP && sp <= GSTACK) ? sp : GSTACK;\n"
        "    CPU.r[R_LR] = SENTINEL;\n"
        "    CPU.r[R_PC] = pc & ~1u;\n"
        "    CPU.cpsr = (pc & 1) ? 0x20 : 0;\n"
        "    Gunk = 0;\n"
        "    for (int n = 0; n < 2000000; n++) {\n"
        "        if (!exec_one()) break;\n"
        "        if (CPU.r[R_PC] == SENTINEL) break;\n"
        "    }\n"
        "    int32_t r = (int32_t)CPU.r[0];\n"
        "    memcpy(CPU.r, save, sizeof(save)); CPU.cpsr = cpsr;\n"
        "    return r;\n"
        "}"
    )
    s10_new = (
        dyn_bridge
        + "\nstatic int32_t a32_call_inner(uint32_t pc, uint32_t r0, uint32_t r1, uint32_t r2, uint32_t r3)\n"
        "{\n"
        "    a32_cpu save_cpu = CPU;\n"
        "    uint8_t save_itn = ITn, save_itc = ITcond, save_itm = ITmask;\n"
        "    uint32_t sp = CPU.r[R_SP];\n"
        "    memset(CPU.r, 0, sizeof(CPU.r));\n"
        "    CPU.r[0] = r0; CPU.r[1] = r1; CPU.r[2] = r2; CPU.r[3] = r3;\n"
        "    CPU.r[R_SP] = (sp >= GHEAP && sp <= GSTACK) ? sp : GSTACK;\n"
        "    CPU.r[R_LR] = SENTINEL;\n"
        "    CPU.r[R_PC] = pc & ~1u;\n"
        "    CPU.cpsr = (pc & 1) ? 0x30u : 0x10u;\n"
        "    Gunk = 0;\n"
        "    ITn = 0;\n"
        "    GalDynarmicCallbacks dcb = {\n"
        "        .gmem = Gmem,\n"
        "        .gcap = Gcap,\n"
        "        .user_ctx = NULL,\n"
        "        .on_import = a32_dyn_import_cb,\n"
        "        .on_linux_svc = a32_dyn_svc_cb,\n"
        "        .on_interp_fallback = a32_dyn_fallback_cb,\n"
        "    };\n"
        "    if (gal_dynarmic_a32_run(&dcb, SENTINEL, CPU.r, &CPU.cpsr, &CPU.fpscr, CPU.d)) {\n"
        "        Gused_jit = true;\n"
        "    } else {\n"
        "        for (int n = 0; n < 2000000; n++) {\n"
        "            if (!exec_one()) break;\n"
        "            if (CPU.r[R_PC] == SENTINEL) break;\n"
        "        }\n"
        "    }\n"
        "    int32_t r = (int32_t)CPU.r[0];\n"
        "    CPU = save_cpu;\n"
        "    ITn = save_itn; ITcond = save_itc; ITmask = save_itm;\n"
        "    return r;\n"
        "}"
    )
    if s10_old not in txt:
        raise RuntimeError("husk-tl-arm32.c a32_call_inner anchor missing")
    txt = txt.replace(s10_old, s10_new, 1)

    s11_old = "    Gused = true;\n    tl_log_line(\"a32: mapped"
    s11_new = "    gal_dynarmic_invalidate_cache();\n    Gused = true;\n    tl_log_line(\"a32: mapped"
    if s11_old not in txt:
        raise RuntimeError("husk-tl-arm32.c tl_a32_map Gused anchor missing")
    return txt.replace(s11_old, s11_new, 1)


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
        (tln / "husk-tl-arm32.h", patch_arm32_h),
        (tln / "husk-tl-arm32.c", patch_arm32_c),
        (tln / "husk-tl-ld.c", patch_ld_c),
    ]
    changed = 0
    for p, fn in targets:
        if patch_file(p, fn):
            changed += 1
    print(f"Husk iOS patches ensured ({changed} files updated, marker={MARKER}).")


if __name__ == "__main__":
    main()
