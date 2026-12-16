#ifndef GAL_ARCHIVE_H
#define GAL_ARCHIVE_H

#include "gal_core_abi.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef bool (*gal_archive_decode_name_fn)(
    const uint8_t *raw_bytes,
    size_t raw_len,
    char *out_utf8,
    size_t out_cap,
    void *userdata
);

/* Return false to cancel extraction immediately. */
typedef bool (*gal_archive_progress_fn)(
    uint64_t entries_done,
    uint64_t bytes_written,
    const char *current_entry_utf8,
    void *userdata
);

/* Return false to stop scanning remaining entries early. */
typedef bool (*gal_archive_entry_visit_fn)(
    const char *entry_path_utf8,
    bool is_dir,
    uint64_t uncompressed_size,
    void *userdata
);

/*
 * Header-only streaming directory scan for ZIP/APK/XAPK/RAR/7z/TAR.
 * Skips payload decompression so large APKs are sniffed in milliseconds with minimal RAM.
 */
GAL_API gal_result_t gal_archive_list_entries(
    const char *archive_path,
    gal_archive_decode_name_fn name_decoder,
    gal_archive_entry_visit_fn visitor,
    void *userdata,
    char *err_buf,
    size_t err_buf_size
);

/*
 * Streams ZIP/RAR/7z/TAR/APK extraction directly to disk in 64KB chunks using libarchive.
 * Enforces ZipSlip/path-traversal protection and supports Shift-JIS/GBK entry name decoding.
 */
GAL_API gal_result_t gal_archive_extract_stream(
    const char *archive_path,
    const char *dest_dir,
    gal_archive_decode_name_fn name_decoder,
    gal_archive_progress_fn progress_cb,
    void *userdata,
    char *err_buf,
    size_t err_buf_size
);

#ifdef __cplusplus
}
#endif

#endif /* GAL_ARCHIVE_H */
