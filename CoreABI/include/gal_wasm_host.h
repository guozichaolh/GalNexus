#ifndef GAL_WASM_HOST_H
#define GAL_WASM_HOST_H

#include "gal_core_abi.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct gal_wasm_module gal_wasm_module_t;

GAL_API gal_result_t gal_wasm_init(bool jit_enabled, uint32_t memory_limit_mb);
GAL_API void gal_wasm_shutdown(void);

GAL_API gal_result_t gal_wasm_load_module(
    const uint8_t *wasm_bytes,
    size_t wasm_size,
    gal_wasm_module_t **out_module,
    char *err_buf,
    size_t err_buf_len
);

GAL_API gal_result_t gal_wasm_call_i32_2(
    gal_wasm_module_t *mod,
    const char *func_name,
    int32_t a,
    int32_t b,
    int32_t *out_result
);

GAL_API gal_result_t gal_wasm_transform_buffer(
    gal_wasm_module_t *mod,
    const char *func_name,
    uint8_t *buffer,
    uint32_t length,
    uint32_t key_or_offset
);

GAL_API void gal_wasm_unload_module(gal_wasm_module_t **mod);

#ifdef __cplusplus
}
#endif

#endif /* GAL_WASM_HOST_H */
