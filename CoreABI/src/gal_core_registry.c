#include "gal_core_abi.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define GAL_MAX_REGISTERED_CORES 64

struct gal_core_handle {
    const gal_core_vtable_t *vtable;
    void *core_ctx;
    bool game_loaded;
    char last_error[256];
};

static const gal_core_vtable_t *g_registered_vtables[GAL_MAX_REGISTERED_CORES];
static size_t g_registered_count = 0;
static pthread_mutex_t g_registry_mutex = PTHREAD_MUTEX_INITIALIZER;

static void gal_set_handle_error(gal_core_handle_t *handle, const char *msg) {
    if (!handle) {
        return;
    }
    if (!msg) {
        handle->last_error[0] = '\0';
        return;
    }
    snprintf(handle->last_error, sizeof(handle->last_error), "%s", msg);
}

static bool gal_abi_compatible(uint32_t vtable_abi) {
    uint32_t expected_major = GAL_CORE_ABI_VERSION & 0xFFFF0000u;
    uint32_t actual_major = vtable_abi & 0xFFFF0000u;
    return expected_major == actual_major;
}

GAL_API gal_result_t gal_core_register_vtable(const gal_core_vtable_t *vtable) {
    if (!vtable || !vtable->descriptor.core_id || vtable->descriptor.core_id[0] == '\0') {
        return GAL_ERR_INVALID_ARG;
    }
    if (!gal_abi_compatible(vtable->abi_version)) {
        return GAL_ERR_ABI_MISMATCH;
    }
    if (!vtable->init || !vtable->load_game || !vtable->frame_step || !vtable->teardown) {
        return GAL_ERR_INVALID_ARG;
    }

    pthread_mutex_lock(&g_registry_mutex);
    for (size_t i = 0; i < g_registered_count; ++i) {
        if (strcmp(g_registered_vtables[i]->descriptor.core_id, vtable->descriptor.core_id) == 0) {
            g_registered_vtables[i] = vtable;
            pthread_mutex_unlock(&g_registry_mutex);
            return GAL_OK;
        }
    }
    if (g_registered_count >= GAL_MAX_REGISTERED_CORES) {
        pthread_mutex_unlock(&g_registry_mutex);
        return GAL_ERR_NO_MEMORY;
    }
    g_registered_vtables[g_registered_count++] = vtable;
    pthread_mutex_unlock(&g_registry_mutex);
    return GAL_OK;
}

GAL_API const gal_core_descriptor_t *gal_core_find_descriptor(const char *core_id) {
    if (!core_id || core_id[0] == '\0') {
        return NULL;
    }
    const gal_core_descriptor_t *found = NULL;
    pthread_mutex_lock(&g_registry_mutex);
    for (size_t i = 0; i < g_registered_count; ++i) {
        if (strcmp(g_registered_vtables[i]->descriptor.core_id, core_id) == 0) {
            found = &g_registered_vtables[i]->descriptor;
            break;
        }
    }
    pthread_mutex_unlock(&g_registry_mutex);
    return found;
}

GAL_API size_t gal_core_list_descriptors(const gal_core_descriptor_t **out_list, size_t max_count) {
    pthread_mutex_lock(&g_registry_mutex);
    size_t total = g_registered_count;
    if (out_list && max_count > 0) {
        size_t copy_count = total < max_count ? total : max_count;
        for (size_t i = 0; i < copy_count; ++i) {
            out_list[i] = &g_registered_vtables[i]->descriptor;
        }
    }
    pthread_mutex_unlock(&g_registry_mutex);
    return total;
}

GAL_API gal_result_t gal_core_init(const char *core_id, const gal_core_init_config_t *config, gal_core_handle_t **out_handle) {
    if (!core_id || !config || !out_handle) {
        return GAL_ERR_INVALID_ARG;
    }
    *out_handle = NULL;
    if (!gal_abi_compatible(config->abi_version)) {
        return GAL_ERR_ABI_MISMATCH;
    }

    const gal_core_vtable_t *vtable = NULL;
    pthread_mutex_lock(&g_registry_mutex);
    for (size_t i = 0; i < g_registered_count; ++i) {
        if (strcmp(g_registered_vtables[i]->descriptor.core_id, core_id) == 0) {
            vtable = g_registered_vtables[i];
            break;
        }
    }
    pthread_mutex_unlock(&g_registry_mutex);

    if (!vtable) {
        return GAL_ERR_CORE_NOT_FOUND;
    }

    gal_core_handle_t *handle = (gal_core_handle_t *)calloc(1, sizeof(gal_core_handle_t));
    if (!handle) {
        return GAL_ERR_NO_MEMORY;
    }
    handle->vtable = vtable;
    handle->game_loaded = false;

    void *ctx = NULL;
    gal_result_t rc = vtable->init(config, &ctx);
    if (rc != GAL_OK) {
        free(handle);
        return rc;
    }
    handle->core_ctx = ctx;
    *out_handle = handle;
    return GAL_OK;
}

GAL_API gal_result_t gal_core_load_game(gal_core_handle_t *handle, const gal_game_launch_params_t *params) {
    if (!handle || !handle->vtable || !params || !params->game_root_path) {
        return GAL_ERR_INVALID_ARG;
    }
    gal_result_t rc = handle->vtable->load_game(handle->core_ctx, params);
    if (rc == GAL_OK) {
        handle->game_loaded = true;
        gal_set_handle_error(handle, NULL);
    } else {
        handle->game_loaded = false;
        const char *core_err = handle->vtable->get_last_error ? handle->vtable->get_last_error(handle->core_ctx) : NULL;
        gal_set_handle_error(handle, core_err ? core_err : "Core failed to load game");
    }
    return rc;
}

GAL_API gal_result_t gal_core_frame_step(gal_core_handle_t *handle, double delta_seconds) {
    if (!handle || !handle->vtable) {
        return GAL_ERR_INVALID_ARG;
    }
    if (!handle->game_loaded) {
        gal_set_handle_error(handle, "frame_step called before load_game succeeded");
        return GAL_ERR_NOT_INITIALIZED;
    }
    return handle->vtable->frame_step(handle->core_ctx, delta_seconds);
}

GAL_API gal_result_t gal_core_send_input(gal_core_handle_t *handle, const gal_input_event_t *event) {
    if (!handle || !handle->vtable || !event) {
        return GAL_ERR_INVALID_ARG;
    }
    if (!handle->game_loaded) {
        return GAL_ERR_NOT_INITIALIZED;
    }
    if (!handle->vtable->send_input) {
        return GAL_ERR_UNSUPPORTED;
    }
    return handle->vtable->send_input(handle->core_ctx, event);
}

GAL_API gal_result_t gal_core_get_video_surface(gal_core_handle_t *handle, gal_video_surface_t *out_surface) {
    if (!handle || !handle->vtable || !out_surface) {
        return GAL_ERR_INVALID_ARG;
    }
    memset(out_surface, 0, sizeof(*out_surface));
    if (!handle->game_loaded) {
        return GAL_ERR_NOT_INITIALIZED;
    }
    if (!handle->vtable->get_video_surface) {
        return GAL_ERR_UNSUPPORTED;
    }
    return handle->vtable->get_video_surface(handle->core_ctx, out_surface);
}

GAL_API uint32_t gal_core_audio_callback(gal_core_handle_t *handle, float *out_interleaved_pcm, uint32_t frame_count, uint32_t sample_rate, uint32_t channels) {
    if (!handle || !handle->vtable || !out_interleaved_pcm || frame_count == 0 || channels == 0) {
        return 0;
    }
    if (!handle->game_loaded || !handle->vtable->audio_callback) {
        memset(out_interleaved_pcm, 0, (size_t)frame_count * channels * sizeof(float));
        return 0;
    }
    return handle->vtable->audio_callback(handle->core_ctx, out_interleaved_pcm, frame_count, sample_rate, channels);
}

GAL_API gal_result_t gal_core_save_state(gal_core_handle_t *handle, uint32_t slot, const char *state_path) {
    if (!handle || !handle->vtable || !state_path) {
        return GAL_ERR_INVALID_ARG;
    }
    if (!handle->game_loaded) {
        return GAL_ERR_NOT_INITIALIZED;
    }
    if (!handle->vtable->save_state) {
        return GAL_ERR_UNSUPPORTED;
    }
    return handle->vtable->save_state(handle->core_ctx, slot, state_path);
}

GAL_API gal_result_t gal_core_load_state(gal_core_handle_t *handle, uint32_t slot, const char *state_path) {
    if (!handle || !handle->vtable || !state_path) {
        return GAL_ERR_INVALID_ARG;
    }
    if (!handle->game_loaded) {
        return GAL_ERR_NOT_INITIALIZED;
    }
    if (!handle->vtable->load_state) {
        return GAL_ERR_UNSUPPORTED;
    }
    return handle->vtable->load_state(handle->core_ctx, slot, state_path);
}

GAL_API void gal_core_notify_memory_pressure(gal_core_handle_t *handle, gal_memory_pressure_t level) {
    if (!handle || !handle->vtable || !handle->vtable->notify_memory_pressure) {
        return;
    }
    handle->vtable->notify_memory_pressure(handle->core_ctx, level);
}

GAL_API void gal_core_notify_jit_state_changed(gal_core_handle_t *handle, bool jit_available, bool jit_enabled, uint32_t cache_limit_mb) {
    if (!handle || !handle->vtable || !handle->vtable->notify_jit_state_changed) {
        return;
    }
    handle->vtable->notify_jit_state_changed(handle->core_ctx, jit_available, jit_enabled, cache_limit_mb);
}

GAL_API void gal_core_set_text_hook(gal_core_handle_t *handle, bool enabled) {
    if (!handle || !handle->vtable || !handle->vtable->set_text_hook_enabled) {
        return;
    }
    handle->vtable->set_text_hook_enabled(handle->core_ctx, enabled);
}

GAL_API void gal_core_set_encoding_override(gal_core_handle_t *handle, const char *encoding_name) {
    if (!handle || !handle->vtable || !handle->vtable->set_encoding_override) {
        return;
    }
    handle->vtable->set_encoding_override(handle->core_ctx, encoding_name);
}

GAL_API const char *gal_core_get_last_error(const gal_core_handle_t *handle) {
    if (!handle) {
        return "Invalid null core handle";
    }
    if (handle->vtable && handle->vtable->get_last_error && handle->core_ctx) {
        const char *core_err = handle->vtable->get_last_error(handle->core_ctx);
        if (core_err && core_err[0] != '\0') {
            return core_err;
        }
    }
    return handle->last_error;
}

GAL_API void gal_core_teardown(gal_core_handle_t **handle) {
    if (!handle || !*handle) {
        return;
    }
    gal_core_handle_t *h = *handle;
    if (h->vtable && h->vtable->teardown) {
        h->vtable->teardown(h->core_ctx);
    }
    memset(h, 0, sizeof(*h));
    free(h);
    *handle = NULL;
}
