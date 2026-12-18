#ifndef GAL_DYNARMIC_BRIDGE_H
#define GAL_DYNARMIC_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct GalDynarmicCallbacks {
    uint8_t *gmem;
    size_t gcap;
    void *user_ctx;
    void (*on_import)(void *user_ctx, int idx, uint32_t regs[16], uint32_t *cpsr);
    bool (*on_linux_svc)(void *user_ctx, uint32_t regs[16], uint32_t *cpsr);
    bool (*on_interp_fallback)(void *user_ctx, uint32_t pc, size_t count,
                               uint32_t regs[16], uint32_t *cpsr,
                               uint32_t *fpscr, uint64_t d[16]);
} GalDynarmicCallbacks;

void gal_dynarmic_set_enabled(bool enabled);
bool gal_dynarmic_is_enabled(void);

/* 32-48 MiB circular JIT code cache cap (clamped to [8 MiB, 48 MiB]). */
void gal_dynarmic_set_code_cache_limit(size_t bytes);
size_t gal_dynarmic_get_code_cache_limit(void);
size_t gal_dynarmic_get_mapped_bytes(void);

/*
 * Run a single guest invocation at initial pc with regs[0..15] / cpsr / fpscr / d[0..15].
 * Returns true if handled by Dynarmic (even if halted at sentinel/abort);
 * returns false if Dynarmic is disabled, unavailable, or re-entrant, so caller runs pure-C fallback.
 */
bool gal_dynarmic_a32_run(const GalDynarmicCallbacks *cb,
                          uint32_t sentinel_va,
                          uint32_t regs[16],
                          uint32_t *cpsr,
                          uint32_t *fpscr,
                          uint64_t d[16]);

/*
 * Self-test ARM32->ARM64 Dynarmic JIT allocation, code emission, execution, and teardown.
 * When JIT is disabled, skips any MAP_JIT allocation and reports pure-C fallback readiness.
 */
bool gal_dynarmic_selftest(char *detail_buf, size_t detail_cap);

/* Tear down the active Dynarmic::A32::Jit instance and munmap JIT code cache. */
void gal_dynarmic_invalidate_cache(void);
void gal_dynarmic_release(void);

#ifdef __cplusplus
}
#endif

#endif /* GAL_DYNARMIC_BRIDGE_H */
