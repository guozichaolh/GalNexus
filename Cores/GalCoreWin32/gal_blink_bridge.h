#ifndef GAL_BLINK_BRIDGE_H
#define GAL_BLINK_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum gal_blink_step_result {
    GAL_BLINK_STEP_BUDGET = 0,
    GAL_BLINK_STEP_SYSENTER = 1,
    GAL_BLINK_STEP_MAGIC_RETURN = 2,
    GAL_BLINK_STEP_ERROR = 3
} gal_blink_step_result_t;

typedef struct gal_blink_cpu_state {
    uint32_t eax;
    uint32_t ecx;
    uint32_t edx;
    uint32_t ebx;
    uint32_t esp;
    uint32_t ebp;
    uint32_t esi;
    uint32_t edi;
    uint32_t eip;
    uint32_t eflags;
    uint32_t fs_base;
    uint8_t xmm[8][16];
    double fpu_st[8];
    int32_t fpu_st_top;
    uint16_t fpu_cw;
    uint16_t fpu_sw;
    bool fpu_sync_valid;
} gal_blink_cpu_state_t;

typedef struct gal_blink_ctx gal_blink_ctx_t;

gal_blink_ctx_t *gal_blink_create(
    uint8_t *guest_mem,
    uint64_t guest_mem_len,
    bool jit_permitted,
    size_t jit_cache_bytes
);

void gal_blink_destroy(gal_blink_ctx_t *ctx);

void gal_blink_set_jit_enabled(gal_blink_ctx_t *ctx, bool enabled);

gal_blink_step_result_t gal_blink_run_slice(
    gal_blink_ctx_t *ctx,
    gal_blink_cpu_state_t *state,
    uint32_t block_budget,
    char *err_buf,
    size_t err_cap
);

void gal_blink_get_stats(
    const gal_blink_ctx_t *ctx,
    bool *out_jit_mapped,
    size_t *out_jit_bytes,
    uint64_t *out_paths_built,
    bool *out_jit_active
);

#ifdef __cplusplus
}
#endif

#endif /* GAL_BLINK_BRIDGE_H */
