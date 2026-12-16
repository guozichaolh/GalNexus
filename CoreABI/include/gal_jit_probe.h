#ifndef GAL_JIT_PROBE_H
#define GAL_JIT_PROBE_H

#include "gal_core_abi.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum gal_jit_txm_status {
    GAL_TXM_NOT_DETECTED = 0,
    GAL_TXM_DETECTED = 1,
    GAL_TXM_UNKNOWN = 2
} gal_jit_txm_status_t;

typedef struct gal_jit_probe_result {
    uint32_t cs_flags;
    bool csops_succeeded;
    bool cs_debugged;
    bool p_traced;
    bool wx_write_protect_supported;
    gal_jit_txm_status_t txm_status;
    bool jit_available_direct;
    bool txm_handshake_required;
    char diagnostic_summary[256];
} gal_jit_probe_result_t;

/*
 * Safe, non-intrusive JIT capability probe.
 * Uses csops(CS_OPS_STATUS), sysctl(P_TRACED), dynamic W^X check, and read-only
 * TXM preboot presence check. Never allocates or writes executable pages.
 */
GAL_API void gal_jit_probe(gal_jit_probe_result_t *out_result);

#ifdef __cplusplus
}
#endif

#endif /* GAL_JIT_PROBE_H */
