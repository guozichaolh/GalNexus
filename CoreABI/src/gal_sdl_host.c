#include "gal_sdl_host.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>

static pthread_once_t g_frame_mutex_once = PTHREAD_ONCE_INIT;
static pthread_mutex_t g_frame_mutex;
static pthread_mutex_t g_audio_mutex = PTHREAD_MUTEX_INITIALIZER;

static uint8_t *g_frame_buf = NULL;
static size_t g_frame_cap = 0;
static uint32_t g_frame_w = 0;
static uint32_t g_frame_h = 0;
static uint32_t g_frame_stride = 0;
static gal_pixel_format_t g_frame_fmt = GAL_PIXEL_FORMAT_UNKNOWN;
static bool g_frame_dirty = false;
static bool g_has_frame = false;

static gal_sdl_audio_pull_fn_t g_audio_fn = NULL;
static void *g_audio_userdata = NULL;

static void gal_init_frame_mutex(void) {
    pthread_mutexattr_t attr;
    pthread_mutexattr_init(&attr);
    pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&g_frame_mutex, &attr);
    pthread_mutexattr_destroy(&attr);
}

static void gal_lock_frame_internal(void) {
    pthread_once(&g_frame_mutex_once, gal_init_frame_mutex);
    pthread_mutex_lock(&g_frame_mutex);
}

static void gal_unlock_frame_internal(void) {
    pthread_mutex_unlock(&g_frame_mutex);
}

GAL_API void gal_sdl_host_lock_frame(void) {
    gal_lock_frame_internal();
}

GAL_API void gal_sdl_host_unlock_frame(void) {
    gal_unlock_frame_internal();
}

GAL_API void gal_sdl_host_submit_frame(
    const void *pixels,
    uint32_t width,
    uint32_t height,
    uint32_t stride_bytes,
    gal_pixel_format_t format
) {
    if (!pixels || width == 0 || height == 0 || stride_bytes == 0) {
        return;
    }
    if ((size_t)height > SIZE_MAX / (size_t)stride_bytes) {
        return;
    }
    size_t required = (size_t)stride_bytes * (size_t)height;

    gal_lock_frame_internal();
    if (required > g_frame_cap) {
        uint8_t *grown = (uint8_t *)realloc(g_frame_buf, required);
        if (!grown) {
            gal_unlock_frame_internal();
            return;
        }
        g_frame_buf = grown;
        g_frame_cap = required;
    }
    memcpy(g_frame_buf, pixels, required);
    g_frame_w = width;
    g_frame_h = height;
    g_frame_stride = stride_bytes;
    g_frame_fmt = format;
    g_frame_dirty = true;
    g_has_frame = true;
    gal_unlock_frame_internal();
}

GAL_API bool gal_sdl_host_get_latest_frame(gal_video_surface_t *out_surface) {
    if (!out_surface) {
        return false;
    }
    memset(out_surface, 0, sizeof(*out_surface));
    gal_lock_frame_internal();
    if (!g_has_frame || !g_frame_buf || g_frame_w == 0 || g_frame_h == 0) {
        gal_unlock_frame_internal();
        return false;
    }
    out_surface->backend = GAL_SURFACE_BACKEND_SOFTWARE_BUFFER;
    out_surface->pixel_format = g_frame_fmt;
    out_surface->width = g_frame_w;
    out_surface->height = g_frame_h;
    out_surface->stride_bytes = g_frame_stride;
    out_surface->pixel_buffer = g_frame_buf;
    out_surface->frame_dirty = g_frame_dirty;
    g_frame_dirty = false;
    gal_unlock_frame_internal();
    return true;
}

GAL_API void gal_sdl_host_set_audio_provider(gal_sdl_audio_pull_fn_t fn, void *userdata) {
    pthread_mutex_lock(&g_audio_mutex);
    g_audio_fn = fn;
    g_audio_userdata = userdata;
    pthread_mutex_unlock(&g_audio_mutex);
}

GAL_API uint32_t gal_sdl_host_pull_audio(
    float *out_pcm,
    uint32_t frame_count,
    uint32_t sample_rate,
    uint32_t channels
) {
    if (!out_pcm || frame_count == 0 || channels == 0) {
        return 0;
    }
    pthread_mutex_lock(&g_audio_mutex);
    gal_sdl_audio_pull_fn_t fn = g_audio_fn;
    void *ud = g_audio_userdata;
    uint32_t produced = 0;
    if (fn) {
        produced = fn(out_pcm, frame_count, sample_rate, channels, ud);
    }
    pthread_mutex_unlock(&g_audio_mutex);

    if (produced < frame_count) {
        size_t zero_start = (size_t)produced * (size_t)channels;
        size_t total_samples = (size_t)frame_count * (size_t)channels;
        memset(out_pcm + zero_start, 0, (total_samples - zero_start) * sizeof(float));
    }
    return produced;
}

GAL_API void gal_sdl_host_reset(void) {
    pthread_mutex_lock(&g_audio_mutex);
    g_audio_fn = NULL;
    g_audio_userdata = NULL;
    pthread_mutex_unlock(&g_audio_mutex);

    gal_lock_frame_internal();
    free(g_frame_buf);
    g_frame_buf = NULL;
    g_frame_cap = 0;
    g_frame_w = 0;
    g_frame_h = 0;
    g_frame_stride = 0;
    g_frame_fmt = GAL_PIXEL_FORMAT_UNKNOWN;
    g_frame_dirty = false;
    g_has_frame = false;
    gal_unlock_frame_internal();
}
