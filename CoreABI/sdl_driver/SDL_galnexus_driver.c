/*
 * GalNexus Virtual SDL2 Video (Framebuffer + ANGLE Metal EGL/GLES) & Pull-Audio Driver.
 * Routes both software framebuffers and ANGLE Metal GLES2/GLES3 swaps into CoreABI's
 * gal_sdl_host ring/front buffer, and pulls SDL audio on demand from AVAudioEngine.
 */
#include "../../SDL_internal.h"

#include "SDL_audio.h"
#include "SDL_hints.h"
#include "SDL_surface.h"
#include "SDL_video.h"

#include "../SDL_pixels_c.h"
#include "../SDL_sysvideo.h"
#include "../../audio/SDL_audio_c.h"
#include "../../audio/SDL_sysaudio.h"
#include "../../events/SDL_events_c.h"
#include "../../events/SDL_keyboard_c.h"
#include "../../events/SDL_mouse_c.h"

#include "gal_sdl_host.h"

#ifdef GALNEXUS_HAVE_ANGLE_EGL
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <EGL/eglext_angle.h>
#include <GLES2/gl2.h>
#include <GLES3/gl3.h>
#include <dlfcn.h>
#endif

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define GALNEXUS_FB_DATA_KEY "_galnexus_fb"

/* ========================================================================= */
/* Virtual Video Driver ("galnexus")                                         */
/* ========================================================================= */

static int GALNEXUS_VideoInit(SDL_VideoDevice *_this) {
    SDL_DisplayMode mode;
    SDL_zero(mode);
    mode.format = SDL_PIXELFORMAT_ARGB8888;
    mode.w = 1280;
    mode.h = 720;
    mode.refresh_rate = 60;
    mode.driverdata = NULL;

    if (SDL_AddBasicVideoDisplay(&mode) < 0) {
        return -1;
    }
    return 0;
}

static void GALNEXUS_VideoQuit(SDL_VideoDevice *_this) {
    (void)_this;
}

static void GALNEXUS_PumpEvents(SDL_VideoDevice *_this) {
    (void)_this;
}

static void GALNEXUS_DestroyWindowFramebuffer(SDL_VideoDevice *_this, SDL_Window *window) {
    (void)_this;
    SDL_Surface *surface = (SDL_Surface *)SDL_SetWindowData(window, GALNEXUS_FB_DATA_KEY, NULL);
    if (surface) {
        SDL_FreeSurface(surface);
    }
}

static int GALNEXUS_CreateWindowFramebuffer(
    SDL_VideoDevice *_this,
    SDL_Window *window,
    Uint32 *format,
    void **pixels,
    int *pitch
) {
    int w = 0;
    int h = 0;
    const Uint32 surface_format = SDL_PIXELFORMAT_ARGB8888;

    GALNEXUS_DestroyWindowFramebuffer(_this, window);

    SDL_GetWindowSizeInPixels(window, &w, &h);
    if (w <= 0) w = 640;
    if (h <= 0) h = 480;

    SDL_Surface *surface = SDL_CreateRGBSurfaceWithFormat(0, w, h, 0, surface_format);
    if (!surface) {
        return -1;
    }

    SDL_SetWindowData(window, GALNEXUS_FB_DATA_KEY, surface);
    SDL_SetMouseFocus(window);
    SDL_SetKeyboardFocus(window);

    *format = surface_format;
    *pixels = surface->pixels;
    *pitch = surface->pitch;

    SDL_VideoDisplay *display = SDL_GetDisplayForWindow(window);
    if (display) {
        SDL_DisplayMode mode;
        int disp_idx = SDL_GetIndexOfDisplay(display);
        if (SDL_GetCurrentDisplayMode(disp_idx, &mode) == 0) {
            mode.w = w;
            mode.h = h;
            mode.format = surface_format;
            SDL_SetCurrentDisplayMode(display, &mode);
        }
    }
    return 0;
}

static int GALNEXUS_UpdateWindowFramebuffer(
    SDL_VideoDevice *_this,
    SDL_Window *window,
    const SDL_Rect *rects,
    int numrects
) {
    (void)_this;
    (void)rects;
    (void)numrects;

    SDL_Surface *surface = (SDL_Surface *)SDL_GetWindowData(window, GALNEXUS_FB_DATA_KEY);
    if (!surface || !surface->pixels) {
        return -1;
    }

    /*
     * Little-endian SDL_PIXELFORMAT_ARGB8888 stores bytes in memory as B, G, R, A,
     * which maps directly to MTLPixelFormatBGRA8Unorm with zero CPU swizzle.
     */
    gal_sdl_host_submit_frame(
        surface->pixels,
        (uint32_t)surface->w,
        (uint32_t)surface->h,
        (uint32_t)surface->pitch,
        GAL_PIXEL_FORMAT_BGRA8888
    );
    return 0;
}

#ifdef GALNEXUS_HAVE_ANGLE_EGL

typedef struct GalNexusGLContextData {
    EGLDisplay display;
    EGLConfig config;
    EGLSurface surface;
    EGLContext context;
    int width;
    int height;
    int es_major;
    int swap_interval;
    uint8_t *readback_buf;
    uint8_t *flipped_buf;
    size_t buf_capacity;
} GalNexusGLContextData;

static void *g_angle_gles_dl = NULL;

static int GALNEXUS_GL_LoadLibrary(SDL_VideoDevice *_this, const char *path) {
    (void)_this;
    (void)path;
    if (!g_angle_gles_dl) {
        g_angle_gles_dl = dlopen("@rpath/libGLESv2.framework/libGLESv2", RTLD_LAZY | RTLD_NOLOAD);
        if (!g_angle_gles_dl) {
            g_angle_gles_dl = dlopen("@rpath/libGLESv2.framework/libGLESv2", RTLD_LAZY);
        }
    }
    return 0;
}

static void GALNEXUS_GL_UnloadLibrary(SDL_VideoDevice *_this) {
    (void)_this;
}

static void *GALNEXUS_GL_GetProcAddress(SDL_VideoDevice *_this, const char *proc) {
    (void)_this;
    if (!proc || proc[0] == '\0') {
        return NULL;
    }
    void *fn = (void *)eglGetProcAddress(proc);
    if (!fn && g_angle_gles_dl) {
        fn = dlsym(g_angle_gles_dl, proc);
    }
    if (!fn) {
        fn = dlsym(RTLD_DEFAULT, proc);
    }
    return fn;
}

static EGLDisplay galnexus_obtain_angle_metal_display(void) {
    const EGLAttrib metal_attribs[] = {
        EGL_PLATFORM_ANGLE_TYPE_ANGLE,
        EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE,
        EGL_NONE
    };
    EGLDisplay dpy = eglGetPlatformDisplay(EGL_PLATFORM_ANGLE_ANGLE, (void *)EGL_DEFAULT_DISPLAY, metal_attribs);
    if (dpy == EGL_NO_DISPLAY) {
        dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    }
    return dpy;
}

static EGLSurface galnexus_create_pbuffer(EGLDisplay dpy, EGLConfig cfg, int w, int h) {
    const EGLint pb_attribs[] = {
        EGL_WIDTH, (EGLint)w,
        EGL_HEIGHT, (EGLint)h,
        EGL_NONE
    };
    return eglCreatePbufferSurface(dpy, cfg, pb_attribs);
}

static SDL_GLContext GALNEXUS_GL_CreateContext(SDL_VideoDevice *_this, SDL_Window *window) {
    EGLDisplay dpy = galnexus_obtain_angle_metal_display();
    if (dpy == EGL_NO_DISPLAY) {
        SDL_SetError("ANGLE Metal eglGetPlatformDisplay failed (0x%x)", eglGetError());
        return NULL;
    }
    EGLint egl_major = 0;
    EGLint egl_minor = 0;
    if (!eglInitialize(dpy, &egl_major, &egl_minor)) {
        SDL_SetError("ANGLE Metal eglInitialize failed (0x%x)", eglGetError());
        return NULL;
    }
    eglBindAPI(EGL_OPENGL_ES_API);

    int req_major = _this->gl_config.major_version >= 3 ? 3 : 2;
    EGLConfig cfg = NULL;
    EGLint num_cfg = 0;

    if (req_major >= 3) {
        const EGLint es3_attribs[] = {
            EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
            EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
            EGL_RED_SIZE, 8,
            EGL_GREEN_SIZE, 8,
            EGL_BLUE_SIZE, 8,
            EGL_ALPHA_SIZE, 8,
            EGL_DEPTH_SIZE, 24,
            EGL_STENCIL_SIZE, 8,
            EGL_NONE
        };
        eglChooseConfig(dpy, es3_attribs, &cfg, 1, &num_cfg);
    }
    if (num_cfg == 0) {
        req_major = 2;
        const EGLint es2_attribs[] = {
            EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
            EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
            EGL_RED_SIZE, 8,
            EGL_GREEN_SIZE, 8,
            EGL_BLUE_SIZE, 8,
            EGL_ALPHA_SIZE, 8,
            EGL_DEPTH_SIZE, 16,
            EGL_STENCIL_SIZE, 8,
            EGL_NONE
        };
        eglChooseConfig(dpy, es2_attribs, &cfg, 1, &num_cfg);
    }
    if (num_cfg == 0 || !cfg) {
        SDL_SetError("ANGLE Metal eglChooseConfig found no compatible Pbuffer config (0x%x)", eglGetError());
        return NULL;
    }

    int w = 0;
    int h = 0;
    SDL_GetWindowSizeInPixels(window, &w, &h);
    if (w <= 0) w = 640;
    if (h <= 0) h = 480;

    EGLSurface surf = galnexus_create_pbuffer(dpy, cfg, w, h);
    if (surf == EGL_NO_SURFACE) {
        SDL_SetError("ANGLE Metal eglCreatePbufferSurface failed (0x%x)", eglGetError());
        return NULL;
    }

    int actual_major = req_major;
    const EGLint ctx3_attribs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
    const EGLint ctx2_attribs[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
    EGLContext ctx = eglCreateContext(
        dpy,
        cfg,
        EGL_NO_CONTEXT,
        actual_major >= 3 ? ctx3_attribs : ctx2_attribs
    );
    if (ctx == EGL_NO_CONTEXT && actual_major >= 3) {
        actual_major = 2;
        ctx = eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, ctx2_attribs);
    }
    if (ctx == EGL_NO_CONTEXT) {
        eglDestroySurface(dpy, surf);
        SDL_SetError("ANGLE Metal eglCreateContext failed (0x%x)", eglGetError());
        return NULL;
    }

    if (!eglMakeCurrent(dpy, surf, surf, ctx)) {
        eglDestroyContext(dpy, ctx);
        eglDestroySurface(dpy, surf);
        SDL_SetError("ANGLE Metal eglMakeCurrent failed (0x%x)", eglGetError());
        return NULL;
    }

    GalNexusGLContextData *gctx = (GalNexusGLContextData *)SDL_calloc(1, sizeof(GalNexusGLContextData));
    if (!gctx) {
        eglMakeCurrent(dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        eglDestroyContext(dpy, ctx);
        eglDestroySurface(dpy, surf);
        SDL_OutOfMemory();
        return NULL;
    }
    gctx->display = dpy;
    gctx->config = cfg;
    gctx->surface = surf;
    gctx->context = ctx;
    gctx->width = w;
    gctx->height = h;
    gctx->es_major = actual_major;
    gctx->swap_interval = 1;

    _this->gl_config.major_version = actual_major;
    _this->gl_config.minor_version = 0;
    _this->gl_config.profile_mask = SDL_GL_CONTEXT_PROFILE_ES;
    SDL_SetMouseFocus(window);
    SDL_SetKeyboardFocus(window);
    return (SDL_GLContext)gctx;
}

static int GALNEXUS_GL_MakeCurrent(SDL_VideoDevice *_this, SDL_Window *window, SDL_GLContext context) {
    (void)_this;
    (void)window;
    if (!context) {
        EGLDisplay dpy = galnexus_obtain_angle_metal_display();
        if (dpy != EGL_NO_DISPLAY) {
            eglMakeCurrent(dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        }
        return 0;
    }
    GalNexusGLContextData *gctx = (GalNexusGLContextData *)context;
    if (!eglMakeCurrent(gctx->display, gctx->surface, gctx->surface, gctx->context)) {
        return SDL_SetError("ANGLE Metal eglMakeCurrent failed (0x%x)", eglGetError());
    }
    return 0;
}

static void GALNEXUS_GL_GetDrawableSize(SDL_VideoDevice *_this, SDL_Window *window, int *w, int *h) {
    (void)_this;
    int px_w = 0;
    int px_h = 0;
    SDL_GetWindowSizeInPixels(window, &px_w, &px_h);
    if (w) *w = px_w > 0 ? px_w : 640;
    if (h) *h = px_h > 0 ? px_h : 480;
}

static int GALNEXUS_GL_SetSwapInterval(SDL_VideoDevice *_this, int interval) {
    (void)_this;
    GalNexusGLContextData *gctx = (GalNexusGLContextData *)SDL_GL_GetCurrentContext();
    if (!gctx) {
        return SDL_SetError("No active ANGLE context");
    }
    gctx->swap_interval = interval;
    eglSwapInterval(gctx->display, interval);
    return 0;
}

static int GALNEXUS_GL_GetSwapInterval(SDL_VideoDevice *_this) {
    (void)_this;
    GalNexusGLContextData *gctx = (GalNexusGLContextData *)SDL_GL_GetCurrentContext();
    return gctx ? gctx->swap_interval : 0;
}

static int GALNEXUS_GL_SwapWindow(SDL_VideoDevice *_this, SDL_Window *window) {
    (void)_this;
    GalNexusGLContextData *gctx = (GalNexusGLContextData *)SDL_GL_GetCurrentContext();
    if (!gctx) {
        return SDL_SetError("No active ANGLE context for SwapWindow");
    }

    int w = 0;
    int h = 0;
    SDL_GetWindowSizeInPixels(window, &w, &h);
    if (w <= 0) w = gctx->width;
    if (h <= 0) h = gctx->height;

    if (w != gctx->width || h != gctx->height) {
        EGLSurface next_surf = galnexus_create_pbuffer(gctx->display, gctx->config, w, h);
        if (next_surf != EGL_NO_SURFACE) {
            eglMakeCurrent(gctx->display, next_surf, next_surf, gctx->context);
            eglDestroySurface(gctx->display, gctx->surface);
            gctx->surface = next_surf;
            gctx->width = w;
            gctx->height = h;
        } else {
            w = gctx->width;
            h = gctx->height;
        }
    }

    size_t row_bytes = (size_t)w * 4u;
    size_t needed = row_bytes * (size_t)h;
    if (needed > gctx->buf_capacity) {
        uint8_t *r = (uint8_t *)SDL_realloc(gctx->readback_buf, needed);
        if (!r) return SDL_OutOfMemory();
        gctx->readback_buf = r;
        uint8_t *f = (uint8_t *)SDL_realloc(gctx->flipped_buf, needed);
        if (!f) return SDL_OutOfMemory();
        gctx->flipped_buf = f;
        gctx->buf_capacity = needed;
    }

    GLint prev_read_fb = 0;
    GLint prev_draw_fb = 0;
    GLint prev_pack_align = 4;
    glGetIntegerv(GL_PACK_ALIGNMENT, &prev_pack_align);
    if (gctx->es_major >= 3) {
        glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &prev_read_fb);
        glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &prev_draw_fb);
        if (prev_read_fb != 0) {
            glBindFramebuffer(GL_READ_FRAMEBUFFER, 0);
        }
    } else {
        glGetIntegerv(GL_FRAMEBUFFER_BINDING, &prev_read_fb);
        prev_draw_fb = prev_read_fb;
        if (prev_read_fb != 0) {
            glBindFramebuffer(GL_FRAMEBUFFER, 0);
        }
    }

    glFinish();
    glPixelStorei(GL_PACK_ALIGNMENT, 1);
    glReadPixels(0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, gctx->readback_buf);
    glPixelStorei(GL_PACK_ALIGNMENT, prev_pack_align);

    if (gctx->es_major >= 3) {
        if (prev_read_fb != 0) {
            glBindFramebuffer(GL_READ_FRAMEBUFFER, (GLuint)prev_read_fb);
        }
        if (prev_draw_fb != 0) {
            glBindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)prev_draw_fb);
        }
    } else if (prev_read_fb != 0) {
        glBindFramebuffer(GL_FRAMEBUFFER, (GLuint)prev_read_fb);
    }

    eglSwapBuffers(gctx->display, gctx->surface);

    /* OpenGL framebuffer origin is bottom-left; Metal expects top-left row order. */
    for (int y = 0; y < h; ++y) {
        SDL_memcpy(
            gctx->flipped_buf + (size_t)y * row_bytes,
            gctx->readback_buf + (size_t)(h - 1 - y) * row_bytes,
            row_bytes
        );
    }

    gal_sdl_host_submit_frame(
        gctx->flipped_buf,
        (uint32_t)w,
        (uint32_t)h,
        (uint32_t)row_bytes,
        GAL_PIXEL_FORMAT_RGBA8888
    );
    return 0;
}

static void GALNEXUS_GL_DeleteContext(SDL_VideoDevice *_this, SDL_GLContext context) {
    (void)_this;
    GalNexusGLContextData *gctx = (GalNexusGLContextData *)context;
    if (!gctx) {
        return;
    }
    eglMakeCurrent(gctx->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    if (gctx->context != EGL_NO_CONTEXT) {
        eglDestroyContext(gctx->display, gctx->context);
    }
    if (gctx->surface != EGL_NO_SURFACE) {
        eglDestroySurface(gctx->display, gctx->surface);
    }
    SDL_free(gctx->readback_buf);
    SDL_free(gctx->flipped_buf);
    SDL_free(gctx);
}

#endif /* GALNEXUS_HAVE_ANGLE_EGL */

static void GALNEXUS_DeleteDevice(SDL_VideoDevice *device) {
    SDL_free(device);
}

static SDL_VideoDevice *GALNEXUS_CreateDevice(void) {
    const char *hint = SDL_GetHint(SDL_HINT_VIDEODRIVER);
    if (!hint || SDL_strcmp(hint, "galnexus") != 0) {
        return NULL;
    }

    SDL_VideoDevice *device = (SDL_VideoDevice *)SDL_calloc(1, sizeof(SDL_VideoDevice));
    if (!device) {
        SDL_OutOfMemory();
        return NULL;
    }

    device->is_dummy = SDL_FALSE;
    device->VideoInit = GALNEXUS_VideoInit;
    device->VideoQuit = GALNEXUS_VideoQuit;
    device->PumpEvents = GALNEXUS_PumpEvents;
    device->CreateWindowFramebuffer = GALNEXUS_CreateWindowFramebuffer;
    device->UpdateWindowFramebuffer = GALNEXUS_UpdateWindowFramebuffer;
    device->DestroyWindowFramebuffer = GALNEXUS_DestroyWindowFramebuffer;
#ifdef GALNEXUS_HAVE_ANGLE_EGL
    device->GL_LoadLibrary = GALNEXUS_GL_LoadLibrary;
    device->GL_UnloadLibrary = GALNEXUS_GL_UnloadLibrary;
    device->GL_GetProcAddress = GALNEXUS_GL_GetProcAddress;
    device->GL_CreateContext = GALNEXUS_GL_CreateContext;
    device->GL_MakeCurrent = GALNEXUS_GL_MakeCurrent;
    device->GL_GetDrawableSize = GALNEXUS_GL_GetDrawableSize;
    device->GL_SetSwapInterval = GALNEXUS_GL_SetSwapInterval;
    device->GL_GetSwapInterval = GALNEXUS_GL_GetSwapInterval;
    device->GL_SwapWindow = GALNEXUS_GL_SwapWindow;
    device->GL_DeleteContext = GALNEXUS_GL_DeleteContext;
#endif
    device->free = GALNEXUS_DeleteDevice;
    return device;
}

VideoBootStrap GALNEXUS_bootstrap = {
    "galnexus",
    "GalNexus Metal/ANGLE/Framebuffer Video Driver",
    GALNEXUS_CreateDevice,
    NULL
};

/* ========================================================================= */
/* Pull-Based Audio Driver ("galnexus")                                      */
/* ========================================================================= */

struct SDL_PrivateAudioData {
    SDL_AudioDevice *device;
    uint8_t *scratch;
    uint32_t scratch_bytes;
};

static uint32_t GALNEXUS_AudioPullCallback(
    float *out_pcm,
    uint32_t frame_count,
    uint32_t sample_rate,
    uint32_t channels,
    void *userdata
) {
    SDL_AudioDevice *dev = (SDL_AudioDevice *)userdata;
    if (!dev || !dev->hidden || SDL_AtomicGet(&dev->shutdown) || !SDL_AtomicGet(&dev->enabled)) {
        return 0;
    }
    if (SDL_AtomicGet(&dev->paused)) {
        return 0;
    }

    const SDL_AudioSpec *spec = (dev->stream && dev->callbackspec.callback) ? &dev->callbackspec : &dev->spec;
    if (!spec->callback || spec->freq <= 0 || spec->channels == 0) {
        return 0;
    }

    double ratio = (sample_rate > 0) ? ((double)spec->freq / (double)sample_rate) : 1.0;
    uint32_t needed_src_frames = (uint32_t)((double)frame_count * ratio + 2.0);
    if (needed_src_frames == 0) {
        needed_src_frames = frame_count;
    }

    Uint16 sample_bytes = (Uint16)(SDL_AUDIO_BITSIZE(spec->format) / 8);
    if (sample_bytes == 0) sample_bytes = 2;
    uint32_t frame_bytes = sample_bytes * (uint32_t)spec->channels;
    uint32_t cb_size = (spec->size > 0) ? spec->size : (needed_src_frames * frame_bytes);
    uint32_t cb_frames = cb_size / frame_bytes;
    if (cb_frames == 0) cb_frames = 1;

    /* Pull full callback chunks directly so arbitrary AVAudioSourceNode frame requests align cleanly. */
    uint32_t chunks = (needed_src_frames + cb_frames - 1u) / cb_frames;
    uint32_t total_src_bytes = chunks * cb_size;

    struct SDL_PrivateAudioData *priv = dev->hidden;
    if (total_src_bytes > priv->scratch_bytes) {
        uint8_t *grown = (uint8_t *)SDL_realloc(priv->scratch, total_src_bytes);
        if (!grown) {
            return 0;
        }
        priv->scratch = grown;
        priv->scratch_bytes = total_src_bytes;
    }

    SDL_LockMutex(dev->mixer_lock);
    for (uint32_t c = 0; c < chunks; ++c) {
        uint8_t *dst = priv->scratch + c * cb_size;
        SDL_memset(dst, spec->silence, cb_size);
        spec->callback(spec->userdata, dst, (int)cb_size);
    }
    SDL_UnlockMutex(dev->mixer_lock);

    uint32_t src_frames_avail = chunks * cb_frames;
    bool is_float = SDL_AUDIO_ISFLOAT(spec->format) != 0;
    bool is_signed = SDL_AUDIO_ISSIGNED(spec->format) != 0;
    uint8_t src_ch = spec->channels;

    for (uint32_t out_i = 0; out_i < frame_count; ++out_i) {
        double src_pos = (double)out_i * ratio;
        uint32_t s_idx = (uint32_t)src_pos;
        if (s_idx >= src_frames_avail) {
            s_idx = src_frames_avail - 1u;
        }
        for (uint32_t ch = 0; ch < channels; ++ch) {
            uint32_t mapped_ch = (src_ch == 1) ? 0u : (ch % src_ch);
            size_t byte_off = ((size_t)s_idx * (size_t)src_ch + (size_t)mapped_ch) * (size_t)sample_bytes;
            float sample = 0.0f;

            if (is_float && sample_bytes == 4) {
                memcpy(&sample, priv->scratch + byte_off, sizeof(float));
            } else if (is_signed && sample_bytes == 2) {
                int16_t v = 0;
                memcpy(&v, priv->scratch + byte_off, sizeof(int16_t));
                sample = (float)v / 32768.0f;
            } else if (is_signed && sample_bytes == 4) {
                int32_t v = 0;
                memcpy(&v, priv->scratch + byte_off, sizeof(int32_t));
                sample = (float)((double)v / 2147483648.0);
            } else if (!is_signed && sample_bytes == 1) {
                uint8_t v = priv->scratch[byte_off];
                sample = ((float)v - 128.0f) / 128.0f;
            }
            out_pcm[(size_t)out_i * (size_t)channels + (size_t)ch] = sample;
        }
    }

    return frame_count;
}

static int GALNEXUS_AudioOpen(SDL_AudioDevice *_this, const char *devname) {
    (void)devname;
    struct SDL_PrivateAudioData *priv = (struct SDL_PrivateAudioData *)SDL_calloc(1, sizeof(struct SDL_PrivateAudioData));
    if (!priv) {
        return SDL_OutOfMemory();
    }
    priv->device = _this;
    if (_this->spec.freq <= 0) {
        _this->spec.freq = 44100;
    }
    if (_this->spec.channels == 0) {
        _this->spec.channels = 2;
    }
    if (_this->spec.samples == 0) {
        _this->spec.samples = 1024;
    }
    SDL_CalculateAudioSpec(&_this->spec);
    _this->hidden = priv;

    gal_sdl_host_set_audio_provider(GALNEXUS_AudioPullCallback, _this);
    return 0;
}

static void GALNEXUS_AudioClose(SDL_AudioDevice *_this) {
    gal_sdl_host_set_audio_provider(NULL, NULL);
    if (_this->hidden) {
        SDL_free(_this->hidden->scratch);
        SDL_free(_this->hidden);
        _this->hidden = NULL;
    }
}

static SDL_bool GALNEXUS_AudioInit(SDL_AudioDriverImpl *impl) {
    impl->OpenDevice = GALNEXUS_AudioOpen;
    impl->CloseDevice = GALNEXUS_AudioClose;
    impl->HasCaptureSupport = SDL_FALSE;
    impl->AllowsArbitraryDeviceNames = SDL_TRUE;
    impl->ProvidesOwnCallbackThread = SDL_TRUE;
    impl->OnlyHasDefaultOutputDevice = SDL_TRUE;
    impl->SupportsNonPow2Samples = SDL_TRUE;
    return SDL_TRUE;
}

AudioBootStrap GALNEXUSAUDIO_bootstrap = {
    "galnexus",
    "GalNexus AVAudioEngine Pull Audio Driver",
    GALNEXUS_AudioInit,
    SDL_FALSE
};
