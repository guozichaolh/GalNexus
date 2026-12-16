#ifndef GAL_MEMORY_MONITOR_H
#define GAL_MEMORY_MONITOR_H

#include "gal_core_abi.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct gal_memory_snapshot {
    uint64_t physical_memory_bytes;
    uint64_t available_memory_bytes;
    uint32_t recommended_jit_cache_mb;
    uint32_t max_jit_cache_mb;
    bool jit_ring_buffer_enabled;
    uint32_t recommended_texture_cache_mb;
    uint32_t max_texture_cache_mb;
    uint32_t low_memory_evict_threshold_mb;
    bool is_low_ram_device;
} gal_memory_snapshot_t;

GAL_API void gal_memory_get_snapshot(gal_memory_snapshot_t *out_snapshot);

#ifdef __cplusplus
}
#endif

#endif /* GAL_MEMORY_MONITOR_H */
