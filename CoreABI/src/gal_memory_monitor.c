#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE
#endif

#include "gal_memory_monitor.h"

#include <string.h>

#ifdef __APPLE__
#include <TargetConditionals.h>
#include <sys/sysctl.h>
#if TARGET_OS_IOS
#include <os/proc.h>
#endif
#endif

GAL_API void gal_memory_get_snapshot(gal_memory_snapshot_t *out_snapshot) {
    if (!out_snapshot) {
        return;
    }
    memset(out_snapshot, 0, sizeof(*out_snapshot));

    uint64_t phys_bytes = 0;
    uint64_t avail_bytes = 0;

#ifdef __APPLE__
    size_t sz = sizeof(phys_bytes);
    if (sysctlbyname("hw.memsize", &phys_bytes, &sz, NULL, 0) != 0) {
        phys_bytes = 4ULL * 1024ULL * 1024ULL * 1024ULL;
    }
#if TARGET_OS_IOS
    avail_bytes = (uint64_t)os_proc_available_memory();
#if TARGET_OS_SIMULATOR
    if (avail_bytes == 0) {
        avail_bytes = phys_bytes / 2ULL;
    }
#endif
#else
    avail_bytes = phys_bytes / 2ULL;
#endif
#else
    phys_bytes = 4ULL * 1024ULL * 1024ULL * 1024ULL;
    avail_bytes = 1024ULL * 1024ULL * 1024ULL;
#endif

    out_snapshot->physical_memory_bytes = phys_bytes;
    out_snapshot->available_memory_bytes = avail_bytes;
    out_snapshot->jit_ring_buffer_enabled = true;
    out_snapshot->low_memory_evict_threshold_mb = 250u;

    /* 4GB devices report slightly under 4 GiB usable physical RAM (~3.7-4.0 GiB). */
    const uint64_t four_point_five_gb = (uint64_t)(4.5 * 1024.0 * 1024.0 * 1024.0);
    const uint64_t six_point_five_gb = (uint64_t)(6.5 * 1024.0 * 1024.0 * 1024.0);

    if (phys_bytes <= four_point_five_gb) {
        out_snapshot->is_low_ram_device = true;
        out_snapshot->recommended_jit_cache_mb = 32u;
        out_snapshot->max_jit_cache_mb = 48u;
        out_snapshot->recommended_texture_cache_mb = 384u;
        out_snapshot->max_texture_cache_mb = 500u;
    } else if (phys_bytes <= six_point_five_gb) {
        out_snapshot->is_low_ram_device = false;
        out_snapshot->recommended_jit_cache_mb = 64u;
        out_snapshot->max_jit_cache_mb = 96u;
        out_snapshot->recommended_texture_cache_mb = 640u;
        out_snapshot->max_texture_cache_mb = 768u;
    } else {
        out_snapshot->is_low_ram_device = false;
        out_snapshot->recommended_jit_cache_mb = 128u;
        out_snapshot->max_jit_cache_mb = 128u;
        out_snapshot->recommended_texture_cache_mb = 1024u;
        out_snapshot->max_texture_cache_mb = 1280u;
    }
}
