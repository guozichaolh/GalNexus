/*
 * GalNexus Virtual SDL2 Video + Pull-Audio Driver for iOS (Camp B-E Native Cores).
 * Routes SDL_Window framebuffers into CoreABI's gal_sdl_host ring/front buffer and
 * pulls SDL audio synchronously on demand from AVAudioEngine.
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
    device->free = GALNEXUS_DeleteDevice;
    return device;
}

VideoBootStrap GALNEXUS_bootstrap = {
    "galnexus",
    "GalNexus Metal/Framebuffer Video Driver",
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
