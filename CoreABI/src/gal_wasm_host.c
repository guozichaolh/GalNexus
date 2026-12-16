#include "gal_wasm_host.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wasm_export.h>

struct gal_wasm_module {
    uint8_t *owned_bytes;
    wasm_module_t module;
    wasm_module_inst_t inst;
    wasm_exec_env_t exec_env;
};

static pthread_mutex_t g_wasm_mutex = PTHREAD_MUTEX_INITIALIZER;
static uint32_t g_wasm_refcount = 0;

GAL_API gal_result_t gal_wasm_init(bool jit_enabled, uint32_t memory_limit_mb) {
    pthread_mutex_lock(&g_wasm_mutex);
    if (g_wasm_refcount == 0) {
        RuntimeInitArgs init_args;
        memset(&init_args, 0, sizeof(init_args));
        init_args.mem_alloc_type = Alloc_With_System_Allocator;
        if (!wasm_runtime_full_init(&init_args)) {
            pthread_mutex_unlock(&g_wasm_mutex);
            return GAL_ERR_RUNTIME_FAULT;
        }
        if (jit_enabled && wasm_runtime_is_running_mode_supported(Mode_Fast_JIT)) {
            wasm_runtime_set_default_running_mode(Mode_Fast_JIT);
        } else {
            wasm_runtime_set_default_running_mode(Mode_Interp);
        }
        (void)memory_limit_mb;
    }
    ++g_wasm_refcount;
    pthread_mutex_unlock(&g_wasm_mutex);
    return GAL_OK;
}

GAL_API void gal_wasm_shutdown(void) {
    pthread_mutex_lock(&g_wasm_mutex);
    if (g_wasm_refcount > 0) {
        --g_wasm_refcount;
        if (g_wasm_refcount == 0) {
            wasm_runtime_destroy();
        }
    }
    pthread_mutex_unlock(&g_wasm_mutex);
}

GAL_API gal_result_t gal_wasm_load_module(
    const uint8_t *wasm_bytes,
    size_t wasm_size,
    gal_wasm_module_t **out_module,
    char *err_buf,
    size_t err_buf_len
) {
    if (!wasm_bytes || wasm_size == 0 || wasm_size > UINT32_MAX || !out_module) {
        return GAL_ERR_INVALID_ARG;
    }
    *out_module = NULL;

    pthread_mutex_lock(&g_wasm_mutex);
    if (g_wasm_refcount == 0) {
        pthread_mutex_unlock(&g_wasm_mutex);
        return GAL_ERR_NOT_INITIALIZED;
    }
    pthread_mutex_unlock(&g_wasm_mutex);

    gal_wasm_module_t *mod = (gal_wasm_module_t *)calloc(1, sizeof(gal_wasm_module_t));
    if (!mod) {
        return GAL_ERR_NO_MEMORY;
    }
    mod->owned_bytes = (uint8_t *)malloc(wasm_size);
    if (!mod->owned_bytes) {
        free(mod);
        return GAL_ERR_NO_MEMORY;
    }
    memcpy(mod->owned_bytes, wasm_bytes, wasm_size);

    char local_err[256] = {0};
    char *err_target = (err_buf && err_buf_len > 0) ? err_buf : local_err;
    uint32_t err_cap = (err_buf && err_buf_len > 0) ? (uint32_t)err_buf_len : (uint32_t)sizeof(local_err);

    mod->module = wasm_runtime_load(mod->owned_bytes, (uint32_t)wasm_size, err_target, err_cap);
    if (!mod->module) {
        free(mod->owned_bytes);
        free(mod);
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    mod->inst = wasm_runtime_instantiate(mod->module, 64u * 1024u, 1024u * 1024u, err_target, err_cap);
    if (!mod->inst) {
        wasm_runtime_unload(mod->module);
        free(mod->owned_bytes);
        free(mod);
        return GAL_ERR_RUNTIME_FAULT;
    }

    mod->exec_env = wasm_runtime_create_exec_env(mod->inst, 64u * 1024u);
    if (!mod->exec_env) {
        wasm_runtime_deinstantiate(mod->inst);
        wasm_runtime_unload(mod->module);
        free(mod->owned_bytes);
        free(mod);
        return GAL_ERR_NO_MEMORY;
    }

    *out_module = mod;
    return GAL_OK;
}

GAL_API gal_result_t gal_wasm_call_i32_2(
    gal_wasm_module_t *mod,
    const char *func_name,
    int32_t a,
    int32_t b,
    int32_t *out_result
) {
    if (!mod || !mod->inst || !mod->exec_env || !func_name || !out_result) {
        return GAL_ERR_INVALID_ARG;
    }
    wasm_function_inst_t fn = wasm_runtime_lookup_function(mod->inst, func_name);
    if (!fn) {
        return GAL_ERR_CORE_NOT_FOUND;
    }
    uint32_t argv[2] = { (uint32_t)a, (uint32_t)b };
    if (!wasm_runtime_call_wasm(mod->exec_env, fn, 2u, argv)) {
        return GAL_ERR_RUNTIME_FAULT;
    }
    *out_result = (int32_t)argv[0];
    return GAL_OK;
}

GAL_API gal_result_t gal_wasm_transform_buffer(
    gal_wasm_module_t *mod,
    const char *func_name,
    uint8_t *buffer,
    uint32_t length,
    uint32_t key_or_offset
) {
    if (!mod || !mod->inst || !mod->exec_env || !func_name || !buffer || length == 0) {
        return GAL_ERR_INVALID_ARG;
    }
    wasm_function_inst_t fn = wasm_runtime_lookup_function(mod->inst, func_name);
    if (!fn) {
        return GAL_ERR_CORE_NOT_FOUND;
    }

    void *native_ptr = NULL;
    uint64_t app_addr = wasm_runtime_module_malloc(mod->inst, (uint64_t)length, &native_ptr);
    if (app_addr == 0 || !native_ptr) {
        return GAL_ERR_NO_MEMORY;
    }
    memcpy(native_ptr, buffer, length);

    uint32_t argv[3] = { (uint32_t)app_addr, length, key_or_offset };
    bool ok = wasm_runtime_call_wasm(mod->exec_env, fn, 3u, argv);
    if (ok) {
        native_ptr = wasm_runtime_addr_app_to_native(mod->inst, app_addr);
        if (native_ptr) {
            memcpy(buffer, native_ptr, length);
        } else {
            ok = false;
        }
    }
    wasm_runtime_module_free(mod->inst, app_addr);
    return ok ? GAL_OK : GAL_ERR_RUNTIME_FAULT;
}

GAL_API void gal_wasm_unload_module(gal_wasm_module_t **mod) {
    if (!mod || !*mod) {
        return;
    }
    gal_wasm_module_t *m = *mod;
    if (m->exec_env) {
        wasm_runtime_destroy_exec_env(m->exec_env);
    }
    if (m->inst) {
        wasm_runtime_deinstantiate(m->inst);
    }
    if (m->module) {
        wasm_runtime_unload(m->module);
    }
    free(m->owned_bytes);
    free(m);
    *mod = NULL;
}
