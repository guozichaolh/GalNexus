#ifndef GAL_MMAP_H
#define GAL_MMAP_H

#include "gal_core_abi.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum gal_mmap_advice {
    GAL_MMAP_ADVICE_NORMAL = 0,
    GAL_MMAP_ADVICE_SEQUENTIAL = 1,
    GAL_MMAP_ADVICE_RANDOM = 2,
    GAL_MMAP_ADVICE_DONTNEED = 3
} gal_mmap_advice_t;

typedef struct gal_mmap_region {
    const uint8_t *data;
    size_t size;
    bool is_mapped;
} gal_mmap_region_t;

/*
 * Opens a read-only clean mmap(PROT_READ, MAP_PRIVATE) view of a file and
 * immediately closes the underlying file descriptor so pages do not count
 * against dirty phys_footprint on 4GB RAM iOS devices.
 */
GAL_API gal_result_t gal_mmap_open_readonly(const char *file_path, gal_mmap_region_t *out_region);
GAL_API void gal_mmap_advise(const gal_mmap_region_t *region, size_t offset, size_t length, gal_mmap_advice_t advice);
GAL_API void gal_mmap_close(gal_mmap_region_t *region);

#ifdef __cplusplus
}
#endif

#endif /* GAL_MMAP_H */
