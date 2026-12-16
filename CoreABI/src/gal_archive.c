#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE
#endif

#include "gal_archive.h"
#include "gal_encoding.h"

#include <archive.h>
#include <archive_entry.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

static void gal_write_err(char *err_buf, size_t err_buf_size, const char *msg) {
    if (err_buf && err_buf_size > 0) {
        snprintf(err_buf, err_buf_size, "%s", msg ? msg : "Unknown archive error");
    }
}

static bool gal_mkdir_p(const char *path) {
    if (!path || path[0] == '\0') {
        return false;
    }
    char tmp[PATH_MAX];
    size_t len = strlen(path);
    if (len >= sizeof(tmp)) {
        return false;
    }
    memcpy(tmp, path, len + 1);
    if (len > 1 && tmp[len - 1] == '/') {
        tmp[len - 1] = '\0';
    }
    for (char *p = tmp + 1; *p; ++p) {
        if (*p == '/') {
            *p = '\0';
            if (mkdir(tmp, 0755) != 0 && errno != EEXIST) {
                return false;
            }
            *p = '/';
        }
    }
    if (mkdir(tmp, 0755) != 0 && errno != EEXIST) {
        return false;
    }
    return true;
}

static bool gal_is_valid_utf8_cstr(const char *s) {
    if (!s) {
        return false;
    }
    const uint8_t *p = (const uint8_t *)s;
    while (*p) {
        uint8_t b = *p;
        if (b <= 0x7Fu) {
            ++p;
        } else if (b >= 0xC2u && b <= 0xDFu) {
            if ((p[1] & 0xC0u) != 0x80u) return false;
            p += 2;
        } else if (b >= 0xE0u && b <= 0xEFu) {
            if ((p[1] & 0xC0u) != 0x80u || (p[2] & 0xC0u) != 0x80u) return false;
            p += 3;
        } else if (b >= 0xF0u && b <= 0xF4u) {
            if ((p[1] & 0xC0u) != 0x80u || (p[2] & 0xC0u) != 0x80u || (p[3] & 0xC0u) != 0x80u) return false;
            p += 4;
        } else {
            return false;
        }
    }
    return true;
}

static bool gal_sanitize_rel_path(const char *raw_utf8, char *out_rel, size_t out_cap) {
    if (!raw_utf8 || !out_rel || out_cap == 0) {
        return false;
    }
    char normalized[PATH_MAX];
    size_t len = strlen(raw_utf8);
    if (len == 0 || len >= sizeof(normalized)) {
        return false;
    }
    for (size_t i = 0; i < len; ++i) {
        char c = raw_utf8[i];
        normalized[i] = (c == '\\') ? '/' : c;
    }
    normalized[len] = '\0';

    /* Reject absolute paths or Windows drive prefixes */
    if (normalized[0] == '/' || (len >= 2 && normalized[1] == ':')) {
        return false;
    }

    out_rel[0] = '\0';
    size_t out_len = 0;
    char *cursor = normalized;
    while (*cursor) {
        while (*cursor == '/') {
            ++cursor;
        }
        if (*cursor == '\0') {
            break;
        }
        char *slash = strchr(cursor, '/');
        size_t seg_len = slash ? (size_t)(slash - cursor) : strlen(cursor);
        if (seg_len == 0) {
            break;
        }
        if (seg_len == 1 && cursor[0] == '.') {
            cursor += seg_len;
            continue;
        }
        if (seg_len == 2 && cursor[0] == '.' && cursor[1] == '.') {
            /* ZipSlip traversal rejected */
            return false;
        }
        if (out_len > 0) {
            if (out_len + 1 >= out_cap) {
                return false;
            }
            out_rel[out_len++] = '/';
        }
        if (out_len + seg_len >= out_cap) {
            return false;
        }
        memcpy(out_rel + out_len, cursor, seg_len);
        out_len += seg_len;
        out_rel[out_len] = '\0';
        cursor += seg_len;
    }
    return out_len > 0;
}

static bool gal_write_zeros(FILE *fp, uint64_t count) {
    static const uint8_t zeros[4096] = {0};
    while (count > 0) {
        size_t chunk = count > sizeof(zeros) ? sizeof(zeros) : (size_t)count;
        if (fwrite(zeros, 1, chunk, fp) != chunk) {
            return false;
        }
        count -= chunk;
    }
    return true;
}

static bool gal_resolve_entry_name(
    struct archive_entry *entry,
    gal_archive_decode_name_fn name_decoder,
    void *userdata,
    char *out_buf,
    size_t out_cap
) {
    const char *utf8_name = archive_entry_pathname_utf8(entry);
    const char *raw_name = archive_entry_pathname(entry);

    if (utf8_name && utf8_name[0] != '\0' && gal_is_valid_utf8_cstr(utf8_name)) {
        snprintf(out_buf, out_cap, "%s", utf8_name);
        return true;
    }
    if (!raw_name || raw_name[0] == '\0') {
        return false;
    }
    if (gal_is_valid_utf8_cstr(raw_name)) {
        snprintf(out_buf, out_cap, "%s", raw_name);
        return true;
    }
    if (name_decoder && name_decoder((const uint8_t *)raw_name, strlen(raw_name), out_buf, out_cap, userdata)) {
        return true;
    }
    size_t rlen = strlen(raw_name);
    if (rlen >= out_cap) {
        rlen = out_cap - 1;
    }
    for (size_t i = 0; i < rlen; ++i) {
        uint8_t c = (uint8_t)raw_name[i];
        out_buf[i] = (c < 0x80u) ? (char)c : '_';
    }
    out_buf[rlen] = '\0';
    return true;
}

static struct archive *gal_open_archive_reader(const char *archive_path, char *err_buf, size_t err_buf_size) {
    struct archive *a = archive_read_new();
    if (!a) {
        gal_write_err(err_buf, err_buf_size, "Out of memory allocating archive reader");
        return NULL;
    }
    archive_read_support_filter_all(a);
    archive_read_support_format_zip(a);
    archive_read_support_format_7zip(a);
    archive_read_support_format_rar(a);
    archive_read_support_format_rar5(a);
    archive_read_support_format_tar(a);

    if (archive_read_open_filename(a, archive_path, 65536) != ARCHIVE_OK) {
        gal_write_err(err_buf, err_buf_size, archive_error_string(a));
        archive_read_free(a);
        return NULL;
    }
    return a;
}

GAL_API gal_result_t gal_archive_extract_stream(
    const char *archive_path,
    const char *dest_dir,
    gal_archive_decode_name_fn name_decoder,
    gal_archive_progress_fn progress_cb,
    void *userdata,
    char *err_buf,
    size_t err_buf_size
) {
    if (!archive_path || !dest_dir || archive_path[0] == '\0' || dest_dir[0] == '\0') {
        gal_write_err(err_buf, err_buf_size, "Invalid archive_path or dest_dir");
        return GAL_ERR_INVALID_ARG;
    }

    if (!gal_mkdir_p(dest_dir)) {
        gal_write_err(err_buf, err_buf_size, "Failed to create destination directory");
        return GAL_ERR_IO;
    }

    struct archive *a = gal_open_archive_reader(archive_path, err_buf, err_buf_size);
    if (!a) {
        return GAL_ERR_IO;
    }

    uint64_t entries_done = 0;
    uint64_t total_bytes_written = 0;
    gal_result_t final_rc = GAL_OK;

    struct archive_entry *entry = NULL;
    int r = ARCHIVE_OK;
    while ((r = archive_read_next_header(a, &entry)) == ARCHIVE_OK) {
        /* Reject symlinks and hardlinks to prevent symlink escape attacks */
        mode_t ftype = archive_entry_filetype(entry);
        if (ftype == AE_IFLNK || archive_entry_hardlink(entry) != NULL) {
            archive_read_data_skip(a);
            continue;
        }

        char chosen_name[PATH_MAX];
        if (!gal_resolve_entry_name(entry, name_decoder, userdata, chosen_name, sizeof(chosen_name))) {
            archive_read_data_skip(a);
            continue;
        }

        char safe_rel[PATH_MAX];
        if (!gal_sanitize_rel_path(chosen_name, safe_rel, sizeof(safe_rel))) {
            gal_write_err(err_buf, err_buf_size, "Unsafe or invalid entry path detected");
            final_rc = GAL_ERR_IO;
            break;
        }

        char full_path[PATH_MAX];
        int n = snprintf(full_path, sizeof(full_path), "%s/%s", dest_dir, safe_rel);
        if (n <= 0 || (size_t)n >= sizeof(full_path)) {
            gal_write_err(err_buf, err_buf_size, "Output path exceeds PATH_MAX");
            final_rc = GAL_ERR_IO;
            break;
        }

        if (ftype == AE_IFDIR) {
            if (!gal_mkdir_p(full_path)) {
                gal_write_err(err_buf, err_buf_size, "Failed to create directory entry");
                final_rc = GAL_ERR_IO;
                break;
            }
            ++entries_done;
            if (progress_cb && !progress_cb(entries_done, total_bytes_written, safe_rel, userdata)) {
                final_rc = GAL_ERR_CANCELLED;
                break;
            }
            continue;
        }

        /* Ensure parent directory exists */
        char parent_dir[PATH_MAX];
        snprintf(parent_dir, sizeof(parent_dir), "%s", full_path);
        char *last_slash = strrchr(parent_dir, '/');
        if (last_slash) {
            *last_slash = '\0';
            if (!gal_mkdir_p(parent_dir)) {
                gal_write_err(err_buf, err_buf_size, "Failed to create parent directory");
                final_rc = GAL_ERR_IO;
                break;
            }
        }

        FILE *out_fp = fopen(full_path, "wb");
        if (!out_fp) {
            gal_write_err(err_buf, err_buf_size, "Failed to open output file for writing");
            final_rc = GAL_ERR_IO;
            break;
        }

        const void *block_buf = NULL;
        size_t block_size = 0;
        la_int64_t block_offset = 0;
        la_int64_t cursor_offset = 0;
        int br = ARCHIVE_OK;

        while ((br = archive_read_data_block(a, &block_buf, &block_size, &block_offset)) == ARCHIVE_OK) {
            if (block_offset > cursor_offset) {
                if (!gal_write_zeros(out_fp, (uint64_t)(block_offset - cursor_offset))) {
                    final_rc = GAL_ERR_IO;
                    break;
                }
                total_bytes_written += (uint64_t)(block_offset - cursor_offset);
                cursor_offset = block_offset;
            }
            if (block_size > 0) {
                if (fwrite(block_buf, 1, block_size, out_fp) != block_size) {
                    final_rc = GAL_ERR_IO;
                    break;
                }
                cursor_offset += (la_int64_t)block_size;
                total_bytes_written += (uint64_t)block_size;
            }
        }

        fclose(out_fp);

        if (final_rc != GAL_OK) {
            gal_write_err(err_buf, err_buf_size, "Disk write error while extracting entry");
            break;
        }
        if (br != ARCHIVE_EOF) {
            gal_write_err(err_buf, err_buf_size, archive_error_string(a));
            final_rc = GAL_ERR_IO;
            break;
        }

        ++entries_done;
        if (progress_cb && !progress_cb(entries_done, total_bytes_written, safe_rel, userdata)) {
            final_rc = GAL_ERR_CANCELLED;
            break;
        }
    }

    if (final_rc == GAL_OK && r != ARCHIVE_EOF) {
        gal_write_err(err_buf, err_buf_size, archive_error_string(a));
        final_rc = GAL_ERR_IO;
    }

    archive_read_close(a);
    archive_read_free(a);
    return final_rc;
}

GAL_API gal_result_t gal_archive_list_entries(
    const char *archive_path,
    gal_archive_decode_name_fn name_decoder,
    gal_archive_entry_visit_fn visitor,
    void *userdata,
    char *err_buf,
    size_t err_buf_size
) {
    if (!archive_path || archive_path[0] == '\0' || !visitor) {
        gal_write_err(err_buf, err_buf_size, "Invalid archive_path or visitor");
        return GAL_ERR_INVALID_ARG;
    }

    struct archive *a = gal_open_archive_reader(archive_path, err_buf, err_buf_size);
    if (!a) {
        return GAL_ERR_IO;
    }

    gal_result_t final_rc = GAL_OK;
    struct archive_entry *entry = NULL;
    int r = ARCHIVE_OK;
    while ((r = archive_read_next_header(a, &entry)) == ARCHIVE_OK) {
        mode_t ftype = archive_entry_filetype(entry);
        char chosen_name[PATH_MAX];
        if (gal_resolve_entry_name(entry, name_decoder, userdata, chosen_name, sizeof(chosen_name))) {
            char safe_rel[PATH_MAX];
            if (gal_sanitize_rel_path(chosen_name, safe_rel, sizeof(safe_rel))) {
                la_int64_t sz = archive_entry_size(entry);
                uint64_t usize = sz > 0 ? (uint64_t)sz : 0u;
                bool keep_going = visitor(safe_rel, ftype == AE_IFDIR, usize, userdata);
                if (!keep_going) {
                    archive_read_data_skip(a);
                    break;
                }
            }
        }
        archive_read_data_skip(a);
    }

    if (final_rc == GAL_OK && r != ARCHIVE_OK && r != ARCHIVE_EOF) {
        gal_write_err(err_buf, err_buf_size, archive_error_string(a));
        final_rc = GAL_ERR_IO;
    }

    archive_read_close(a);
    archive_read_free(a);
    return final_rc;
}
