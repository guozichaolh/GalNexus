#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE
#endif

#include "gal_mmap.h"

#include <fcntl.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

GAL_API gal_result_t gal_mmap_open_readonly(const char *file_path, gal_mmap_region_t *out_region) {
    if (!file_path || file_path[0] == '\0' || !out_region) {
        return GAL_ERR_INVALID_ARG;
    }
    memset(out_region, 0, sizeof(*out_region));

    int fd = open(file_path, O_RDONLY);
    if (fd < 0) {
        return GAL_ERR_IO;
    }

    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fd);
        return GAL_ERR_IO;
    }

    if (st.st_size <= 0) {
        close(fd);
        out_region->data = NULL;
        out_region->size = 0;
        out_region->is_mapped = true;
        return GAL_OK;
    }

    if ((uint64_t)st.st_size > (uint64_t)SIZE_MAX) {
        close(fd);
        return GAL_ERR_NO_MEMORY;
    }

    size_t len = (size_t)st.st_size;
    void *ptr = mmap(NULL, len, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);

    if (ptr == MAP_FAILED) {
        return GAL_ERR_IO;
    }

    out_region->data = (const uint8_t *)ptr;
    out_region->size = len;
    out_region->is_mapped = true;
    return GAL_OK;
}

GAL_API void gal_mmap_advise(const gal_mmap_region_t *region, size_t offset, size_t length, gal_mmap_advice_t advice) {
    if (!region || !region->is_mapped || !region->data || region->size == 0) {
        return;
    }
    if (offset >= region->size) {
        return;
    }
    size_t bounded_len = length;
    if (bounded_len == 0 || offset + bounded_len > region->size) {
        bounded_len = region->size - offset;
    }

    long page_sz_raw = sysconf(_SC_PAGESIZE);
    size_t page_sz = page_sz_raw > 0 ? (size_t)page_sz_raw : 4096u;
    uintptr_t raw_start = (uintptr_t)(region->data + offset);
    uintptr_t aligned_start = raw_start & ~(uintptr_t)(page_sz - 1u);
    size_t aligned_len = (size_t)((raw_start - aligned_start) + bounded_len);

    int posix_adv = MADV_NORMAL;
    switch (advice) {
        case GAL_MMAP_ADVICE_SEQUENTIAL:
            posix_adv = MADV_SEQUENTIAL;
            break;
        case GAL_MMAP_ADVICE_RANDOM:
            posix_adv = MADV_RANDOM;
            break;
        case GAL_MMAP_ADVICE_DONTNEED:
#ifdef MADV_FREE
            posix_adv = MADV_FREE;
#else
            posix_adv = MADV_DONTNEED;
#endif
            break;
        case GAL_MMAP_ADVICE_NORMAL:
        default:
            posix_adv = MADV_NORMAL;
            break;
    }

    (void)madvise((void *)aligned_start, aligned_len, posix_adv);
}

GAL_API void gal_mmap_close(gal_mmap_region_t *region) {
    if (!region) {
        return;
    }
    if (region->is_mapped && region->data && region->size > 0) {
        (void)munmap((void *)region->data, region->size);
    }
    memset(region, 0, sizeof(*region));
}
