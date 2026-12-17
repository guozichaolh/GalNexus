#if !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE
#endif

#include "gal_core_abi.h"
#include "gal_native_cores.h"

#include "openbgi.h"
#include "openbgi_ffmovie.h"
#include "bgi/release.h"
#include "bgi/sjis.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define GAL_BGI_PATH_MAX 2048

typedef struct GalBGIContext {
    gal_core_init_config_t config;
    gal_game_launch_params_t params;

    char game_root[GAL_BGI_PATH_MAX];
    char save_dir[GAL_BGI_PATH_MAX];
    char cache_dir[GAL_BGI_PATH_MAX];
    char custom_font[GAL_BGI_PATH_MAX];
    char cwd_rel[GAL_BGI_PATH_MAX];
    char active_game_dir[GAL_BGI_PATH_MAX];
    char registry_path[GAL_BGI_PATH_MAX];
    char last_error[1024];
    char last_dialogue[1024];

    OpenBGI_t *engine;
    bool loaded;
    bool started;
    bool selftest_mode;
    bool text_hook_enabled;
    int script_utf8;
    int audio_lead_ms;

    struct timespec start_ts;

    pthread_mutex_t frame_mutex;
    uint8_t *frame_bgra;
    size_t frame_cap;
    uint32_t width;
    uint32_t height;
    bool frame_dirty;
} GalBGIContext;

typedef struct GalBGIStream {
    FILE *fp;
} GalBGIStream;

typedef struct GalBGIFind {
    char **names;
    uint32_t *attrs;
    size_t count;
    size_t index;
    char pattern[260];
} GalBGIFind;

static void bgi_log(GalBGIContext *ctx, gal_log_level_t lvl, const char *fmt, ...) {
    if (!ctx || !ctx->config.log_cb) {
        return;
    }
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    ctx->config.log_cb(lvl, "galnexus.ethornell", buf, ctx->config.host_userdata);
}

static void bgi_emit_text_hook(GalBGIContext *ctx, const char *speaker, const char *utf8_text) {
    if (!ctx || !ctx->text_hook_enabled || !ctx->config.text_hook_cb || !utf8_text || !utf8_text[0]) {
        return;
    }
    if (strcmp(ctx->last_dialogue, utf8_text) == 0) {
        return;
    }
    snprintf(ctx->last_dialogue, sizeof(ctx->last_dialogue), "%s", utf8_text);
    ctx->config.text_hook_cb(speaker ? speaker : "", utf8_text, ctx->config.host_userdata);
}

static bool path_is_file(const char *path) {
    struct stat st;
    return path && path[0] && stat(path, &st) == 0 && S_ISREG(st.st_mode);
}

static bool path_is_dir(const char *path) {
    struct stat st;
    return path && path[0] && stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}

static int ensure_dir_recursive(const char *dir) {
    char tmp[GAL_BGI_PATH_MAX];
    size_t len;
    if (!dir || !dir[0]) {
        return 0;
    }
    snprintf(tmp, sizeof(tmp), "%s", dir);
    len = strlen(tmp);
    while (len > 1 && tmp[len - 1] == '/') {
        tmp[--len] = '\0';
    }
    for (char *p = tmp + 1; *p; ++p) {
        if (*p == '/') {
            *p = '\0';
            if (tmp[0] && mkdir(tmp, 0755) != 0 && errno != EEXIST) {
                return 0;
            }
            *p = '/';
        }
    }
    if (mkdir(tmp, 0755) != 0 && errno != EEXIST) {
        return 0;
    }
    return 1;
}

static int ensure_parent_dir(const char *file_path) {
    char tmp[GAL_BGI_PATH_MAX];
    char *slash;
    if (!file_path || !file_path[0]) {
        return 0;
    }
    snprintf(tmp, sizeof(tmp), "%s", file_path);
    slash = strrchr(tmp, '/');
    if (!slash || slash == tmp) {
        return 1;
    }
    *slash = '\0';
    return ensure_dir_recursive(tmp);
}

static void trim_trailing_slash(char *path) {
    size_t len = strlen(path);
    while (len > 1 && (path[len - 1] == '/' || path[len - 1] == '\\')) {
        path[--len] = '\0';
    }
}

static void ensure_trailing_slash(const char *src, char *dst, size_t n) {
    size_t len;
    if (!dst || n == 0) {
        return;
    }
    if (!src || !src[0]) {
        dst[0] = '\0';
        return;
    }
    snprintf(dst, n, "%s", src);
    len = strlen(dst);
    if (len > 0 && dst[len - 1] != '/' && len + 1 < n) {
        dst[len] = '/';
        dst[len + 1] = '\0';
    }
}

static bool has_prefix_icase(const char *path, const char *base) {
    size_t blen;
    if (!path || !base || !base[0]) {
        return false;
    }
    blen = strlen(base);
    while (blen > 1 && base[blen - 1] == '/') {
        --blen;
    }
    if (strncasecmp(path, base, blen) != 0) {
        return false;
    }
    return path[blen] == '\0' || path[blen] == '/';
}

/* Case-insensitive UTF-8 path traversal under base_dir; appends exact casing if found. */
static bool resolve_existing_icase(const char *base_dir, const char *rel_utf8, char *out, size_t out_sz) {
    char cur[GAL_BGI_PATH_MAX];
    char work[GAL_BGI_PATH_MAX];
    char *p;
    snprintf(cur, sizeof(cur), "%s", base_dir);
    trim_trailing_slash(cur);
    if (!rel_utf8 || !rel_utf8[0]) {
        snprintf(out, out_sz, "%s", cur);
        return path_is_dir(out) || path_is_file(out);
    }
    snprintf(work, sizeof(work), "%s", rel_utf8);
    p = work;
    while (*p) {
        char *slash = strchr(p, '/');
        if (slash) {
            *slash = '\0';
        }
        if (p[0] != '\0' && strcmp(p, ".") != 0) {
            char candidate[GAL_BGI_PATH_MAX];
            snprintf(candidate, sizeof(candidate), "%s/%s", cur, p);
            struct stat st;
            if (stat(candidate, &st) == 0) {
                snprintf(cur, sizeof(cur), "%s", candidate);
            } else {
                DIR *d = opendir(cur);
                bool found = false;
                if (d) {
                    struct dirent *ent;
                    while ((ent = readdir(d)) != NULL) {
                        if (strcasecmp(ent->d_name, p) == 0) {
                            snprintf(candidate, sizeof(candidate), "%s/%s", cur, ent->d_name);
                            snprintf(cur, sizeof(cur), "%s", candidate);
                            found = true;
                            break;
                        }
                    }
                    closedir(d);
                }
                if (!found) {
                    return false;
                }
            }
        }
        if (!slash) {
            break;
        }
        p = slash + 1;
    }
    snprintf(out, out_sz, "%s", cur);
    return true;
}

/* Convert a Windows game path (Shift-JIS/UTF-8) to a relative forward-slash UTF-8 path under C:. */
static int normalize_game_rel(GalBGIContext *ctx, const char *win_path, char *out_utf8, size_t out_sz) {
    char utf_buf[GAL_BGI_PATH_MAX];
    char parts[64][256];
    int part_count = 0;
    const char *p;
    size_t pos = 0;

    if (!ctx || !win_path) {
        return 0;
    }
    Sjis_ToUtf8(win_path, utf_buf, sizeof(utf_buf), ctx->script_utf8);
    p = utf_buf;

    if (p[0] && p[1] == ':') {
        if ((p[0] | 32) != 'c') {
            return 0;
        }
        p += 2;
    } else if (p[0] != '\\' && p[0] != '/' && ctx->cwd_rel[0]) {
        char cwd_copy[GAL_BGI_PATH_MAX];
        char *tok = cwd_copy;
        snprintf(cwd_copy, sizeof(cwd_copy), "%s", ctx->cwd_rel);
        while (*tok && part_count < 64) {
            char *sep = strchr(tok, '/');
            if (sep) {
                *sep = '\0';
            }
            if (tok[0]) {
                snprintf(parts[part_count++], 256, "%s", tok);
            }
            if (!sep) {
                break;
            }
            tok = sep + 1;
        }
    }

    while (*p) {
        size_t span = strcspn(p, "\\/");
        if (span == 2 && p[0] == '.' && p[1] == '.') {
            if (part_count > 0) {
                --part_count;
            }
        } else if (span > 0 && !(span == 1 && p[0] == '.')) {
            if (part_count < 64) {
                size_t copy_len = span < 255 ? span : 255;
                memcpy(parts[part_count], p, copy_len);
                parts[part_count][copy_len] = '\0';
                ++part_count;
            }
        }
        p += span;
        if (*p) {
            ++p;
        }
    }

    out_utf8[0] = '\0';
    for (int i = 0; i < part_count; ++i) {
        int wrote = snprintf(out_utf8 + pos, out_sz - pos, "%s%s", i > 0 ? "/" : "", parts[i]);
        if (wrote < 0 || (size_t)wrote >= out_sz - pos) {
            return 0;
        }
        pos += (size_t)wrote;
    }
    return 1;
}

static bool resolve_game_read_path(GalBGIContext *ctx, const char *win_path, char *out, size_t out_sz) {
    char rel[GAL_BGI_PATH_MAX];
    if (!normalize_game_rel(ctx, win_path, rel, sizeof(rel))) {
        return false;
    }
    if (ctx->save_dir[0] && resolve_existing_icase(ctx->save_dir, rel, out, out_sz)) {
        return true;
    }
    const char *base = ctx->active_game_dir[0] ? ctx->active_game_dir : ctx->game_root;
    if (base[0] && resolve_existing_icase(base, rel, out, out_sz)) {
        return true;
    }
    return false;
}

static bool resolve_game_write_path(GalBGIContext *ctx, const char *win_path, char *out, size_t out_sz) {
    char rel[GAL_BGI_PATH_MAX];
    if (!ctx || !ctx->save_dir[0] || !normalize_game_rel(ctx, win_path, rel, sizeof(rel))) {
        return false;
    }
    if (!rel[0]) {
        snprintf(out, out_sz, "%s", ctx->save_dir);
        trim_trailing_slash(out);
        return true;
    }
    if (resolve_existing_icase(ctx->save_dir, rel, out, out_sz)) {
        return true;
    }
    snprintf(out, out_sz, "%s/%s", ctx->save_dir, rel);
    return true;
}

/* ---- OpenBGI clock callbacks ---- */
static uint32_t host_ticks_ms(void *user) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    int64_t sec = (int64_t)(now.tv_sec - ctx->start_ts.tv_sec);
    int64_t nsec = (int64_t)(now.tv_nsec - ctx->start_ts.tv_nsec);
    uint64_t ms = (uint64_t)(sec * 1000LL + nsec / 1000000LL);
    return (uint32_t)ms;
}

static int host_perf_ns(void *user, int64_t *out) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    *out = ((int64_t)(now.tv_sec - ctx->start_ts.tv_sec) * 1000000000LL) +
           (int64_t)(now.tv_nsec - ctx->start_ts.tv_nsec);
    return 1;
}

static void host_local_time(void *user, OpenBGI_DateTime_t *out) {
    (void)user;
    struct timespec ts;
    struct tm tm_val;
    clock_gettime(CLOCK_REALTIME, &ts);
    localtime_r(&ts.tv_sec, &tm_val);
    out->year = (uint16_t)(tm_val.tm_year + 1900);
    out->month = (uint16_t)(tm_val.tm_mon + 1);
    out->dayOfWeek = (uint16_t)tm_val.tm_wday;
    out->day = (uint16_t)tm_val.tm_mday;
    out->hour = (uint16_t)tm_val.tm_hour;
    out->minute = (uint16_t)tm_val.tm_min;
    out->second = (uint16_t)tm_val.tm_sec;
    out->millis = (uint16_t)(ts.tv_nsec / 1000000L);
}

static void host_text_encoding(void *user, int utf8) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    if (ctx) {
        ctx->script_utf8 = utf8 != 0;
    }
}

/* ---- OpenBGI font callbacks ---- */
static const char *g_ios_cjk_fonts[] = {
    "/System/Library/Fonts/LanguageSupport/PingFang.ttc",
    "/System/Library/Fonts/Core/HiraginoSansGB.ttc",
    "/System/Library/Fonts/Core/Helvetica.ttc",
    "/System/Library/Fonts/Hiragino Sans.ttc"
};

static int find_fallback_font_file(GalBGIContext *ctx, char *out, size_t out_sz) {
    if (ctx && ctx->custom_font[0] && path_is_file(ctx->custom_font)) {
        snprintf(out, out_sz, "%s", ctx->custom_font);
        return 1;
    }
    if (ctx && ctx->game_root[0]) {
        const char *local_rel[] = {"default.ttf", "font.ttf", "fonts/default.ttf"};
        for (size_t i = 0; i < sizeof(local_rel) / sizeof(local_rel[0]); ++i) {
            char cand[GAL_BGI_PATH_MAX];
            if (resolve_existing_icase(ctx->game_root, local_rel[i], cand, sizeof(cand)) && path_is_file(cand)) {
                snprintf(out, out_sz, "%s", cand);
                return 1;
            }
        }
    }
    if (ctx && ctx->config.font_dir_path && ctx->config.font_dir_path[0]) {
        char cand[GAL_BGI_PATH_MAX];
        snprintf(cand, sizeof(cand), "%s/default.ttf", ctx->config.font_dir_path);
        if (path_is_file(cand)) {
            snprintf(out, out_sz, "%s", cand);
            return 1;
        }
    }
    for (size_t i = 0; i < sizeof(g_ios_cjk_fonts) / sizeof(g_ios_cjk_fonts[0]); ++i) {
        if (path_is_file(g_ios_cjk_fonts[i])) {
            snprintf(out, out_sz, "%s", g_ios_cjk_fonts[i]);
            return 1;
        }
    }
    return 0;
}

static int host_font_find(void *user, const char *family, int serif, int bold, int italic, OpenBGI_FontFile_t *out) {
    (void)family;
    (void)serif;
    (void)bold;
    (void)italic;
    GalBGIContext *ctx = (GalBGIContext *)user;
    if (!out) {
        return 0;
    }
    memset(out, 0, sizeof(*out));
    if (find_fallback_font_file(ctx, out->path, sizeof(out->path))) {
        return OPENBGI_FONT_FOUND;
    }
    return 0;
}

static int host_font_find_char(void *user, uint32_t cp, int serif, int bold, OpenBGI_FontFile_t *out) {
    (void)cp;
    return host_font_find(user, NULL, serif, bold, 0, out);
}

static int host_font_family(void *user, const char *family) {
    (void)user;
    (void)family;
    return OPENBGI_FONT_UNKNOWN;
}

/* ---- OpenBGI files callbacks (read-only gameRoot + writable saveDir overlay) ---- */
static void *host_files_open(void *user, const char *path, int mode) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    char resolved[GAL_BGI_PATH_MAX];
    FILE *fp = NULL;

    if (!ctx || !path) {
        return NULL;
    }
    if (mode == OPENBGI_OPEN_READ) {
        if (!resolve_game_read_path(ctx, path, resolved, sizeof(resolved)) || path_is_dir(resolved)) {
            return NULL;
        }
        fp = fopen(resolved, "rb");
    } else if (mode == OPENBGI_OPEN_CREATE || mode == OPENBGI_OPEN_WRITE) {
        if (!resolve_game_write_path(ctx, path, resolved, sizeof(resolved))) {
            return NULL;
        }
        if (path_is_dir(resolved)) {
            return NULL;
        }
        if (!ensure_parent_dir(resolved)) {
            return NULL;
        }
        if (mode == OPENBGI_OPEN_CREATE) {
            fp = fopen(resolved, "w+b");
        } else {
            fp = fopen(resolved, "r+b");
            if (!fp) {
                fp = fopen(resolved, "w+b");
            }
        }
    }
    if (!fp) {
        return NULL;
    }
    GalBGIStream *s = (GalBGIStream *)calloc(1, sizeof(GalBGIStream));
    if (!s) {
        fclose(fp);
        return NULL;
    }
    s->fp = fp;
    return s;
}

static void host_files_close(void *user, void *f) {
    (void)user;
    GalBGIStream *s = (GalBGIStream *)f;
    if (!s) {
        return;
    }
    if (s->fp) {
        fclose(s->fp);
    }
    free(s);
}

static uint32_t host_files_read(void *user, void *f, void *buf, uint32_t n) {
    (void)user;
    GalBGIStream *s = (GalBGIStream *)f;
    if (!s || !s->fp || !buf || n == 0) {
        return 0;
    }
    return (uint32_t)fread(buf, 1, n, s->fp);
}

static uint32_t host_files_write(void *user, void *f, const void *buf, uint32_t n) {
    (void)user;
    GalBGIStream *s = (GalBGIStream *)f;
    if (!s || !s->fp || !buf || n == 0) {
        return 0;
    }
    return (uint32_t)fwrite(buf, 1, n, s->fp);
}

static int host_files_seek(void *user, void *f, uint64_t pos) {
    (void)user;
    GalBGIStream *s = (GalBGIStream *)f;
    if (!s || !s->fp) {
        return 0;
    }
    return fseeko(s->fp, (off_t)pos, SEEK_SET) == 0 ? 1 : 0;
}

static uint64_t host_files_length(void *user, void *f) {
    (void)user;
    GalBGIStream *s = (GalBGIStream *)f;
    struct stat st;
    if (!s || !s->fp || fstat(fileno(s->fp), &st) != 0) {
        return 0;
    }
    return st.st_size > 0 ? (uint64_t)st.st_size : 0;
}

static int host_files_get_time(void *user, void *f, uint32_t *lo, uint32_t *hi) {
    (void)user;
    GalBGIStream *s = (GalBGIStream *)f;
    struct stat st;
    if (!s || !s->fp || fstat(fileno(s->fp), &st) != 0) {
        return 0;
    }
    uint64_t ft = ((uint64_t)st.st_mtime + 11644473600ULL) * 10000000ULL;
    if (lo) *lo = (uint32_t)(ft & 0xFFFFFFFFu);
    if (hi) *hi = (uint32_t)(ft >> 32);
    return 1;
}

static uint32_t host_files_attrs(void *user, const char *path) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    char resolved[GAL_BGI_PATH_MAX];
    struct stat st;
    if (!resolve_game_read_path(ctx, path, resolved, sizeof(resolved)) || stat(resolved, &st) != 0) {
        return OPENBGI_INVALID_ATTRS;
    }
    return S_ISDIR(st.st_mode) ? OPENBGI_ATTR_DIRECTORY : OPENBGI_ATTR_ARCHIVE;
}

static int host_files_remove(void *user, const char *path) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    char rel[GAL_BGI_PATH_MAX];
    char resolved[GAL_BGI_PATH_MAX];
    if (!ctx || !ctx->save_dir[0] || !normalize_game_rel(ctx, path, rel, sizeof(rel)) || !rel[0]) {
        return 0;
    }
    if (!resolve_existing_icase(ctx->save_dir, rel, resolved, sizeof(resolved))) {
        return 0;
    }
    return unlink(resolved) == 0 ? 1 : 0;
}

static int host_files_move(void *user, const char *from, const char *to) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    char src[GAL_BGI_PATH_MAX], dst[GAL_BGI_PATH_MAX];
    if (!resolve_game_write_path(ctx, from, src, sizeof(src)) ||
        !resolve_game_write_path(ctx, to, dst, sizeof(dst))) {
        return 0;
    }
    ensure_parent_dir(dst);
    return rename(src, dst) == 0 ? 1 : 0;
}

static int host_files_copy(void *user, const char *from, const char *to, int failIfExists) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    char src[GAL_BGI_PATH_MAX], dst[GAL_BGI_PATH_MAX];
    if (!resolve_game_read_path(ctx, from, src, sizeof(src)) ||
        !resolve_game_write_path(ctx, to, dst, sizeof(dst))) {
        return 0;
    }
    if (failIfExists && path_is_file(dst)) {
        return 0;
    }
    ensure_parent_dir(dst);
    FILE *in = fopen(src, "rb");
    if (!in) return 0;
    FILE *out = fopen(dst, "wb");
    if (!out) {
        fclose(in);
        return 0;
    }
    uint8_t buf[16384];
    size_t n;
    int ok = 1;
    while ((n = fread(buf, 1, sizeof(buf), in)) > 0) {
        if (fwrite(buf, 1, n, out) != n) {
            ok = 0;
            break;
        }
    }
    fclose(in);
    fclose(out);
    return ok;
}

static int host_files_make_dir(void *user, const char *path) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    char resolved[GAL_BGI_PATH_MAX];
    if (!resolve_game_write_path(ctx, path, resolved, sizeof(resolved))) {
        return 0;
    }
    if (path_is_dir(resolved)) {
        return 0;
    }
    return ensure_dir_recursive(resolved);
}

static int host_files_remove_dir(void *user, const char *path) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    char rel[GAL_BGI_PATH_MAX], resolved[GAL_BGI_PATH_MAX];
    if (!ctx || !ctx->save_dir[0] || !normalize_game_rel(ctx, path, rel, sizeof(rel)) || !rel[0]) {
        return 0;
    }
    if (!resolve_existing_icase(ctx->save_dir, rel, resolved, sizeof(resolved))) {
        return 0;
    }
    return rmdir(resolved) == 0 ? 1 : 0;
}

static int wildcard_match_icase(const char *pat, const char *str) {
    if (!*pat) return !*str;
    if (*pat == '*') {
        while (*pat == '*') ++pat;
        if (!*pat) return 1;
        for (; *str; ++str) {
            if (wildcard_match_icase(pat, str)) return 1;
        }
        return wildcard_match_icase(pat, str);
    }
    if (!*str) return 0;
    if (*pat == '?' || tolower((unsigned char)*pat) == tolower((unsigned char)*str)) {
        return wildcard_match_icase(pat + 1, str + 1);
    }
    return 0;
}

static void collect_find_dir(const char *dir_path, const char *pat, GalBGIFind *find) {
    DIR *d = opendir(dir_path);
    if (!d) return;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) {
            continue;
        }
        char sjis_name[260];
        Sjis_FromUtf8(ent->d_name, sjis_name, sizeof(sjis_name));
        if (!wildcard_match_icase(pat, sjis_name)) {
            continue;
        }
        bool dup = false;
        for (size_t i = 0; i < find->count; ++i) {
            if (strcasecmp(find->names[i], sjis_name) == 0) {
                dup = true;
                break;
            }
        }
        if (dup) continue;
        char full[GAL_BGI_PATH_MAX];
        snprintf(full, sizeof(full), "%s/%s", dir_path, ent->d_name);
        struct stat st;
        if (stat(full, &st) != 0) continue;
        char **new_names = (char **)realloc(find->names, (find->count + 1) * sizeof(char *));
        uint32_t *new_attrs = (uint32_t *)realloc(find->attrs, (find->count + 1) * sizeof(uint32_t));
        if (!new_names || !new_attrs) {
            if (new_names) find->names = new_names;
            if (new_attrs) find->attrs = new_attrs;
            break;
        }
        find->names = new_names;
        find->attrs = new_attrs;
        find->names[find->count] = strdup(sjis_name);
        find->attrs[find->count] = S_ISDIR(st.st_mode) ? OPENBGI_ATTR_DIRECTORY : OPENBGI_ATTR_ARCHIVE;
        if (find->names[find->count]) {
            ++find->count;
        }
    }
    closedir(d);
}

static void *host_files_find_first(void *user, const char *pattern, OpenBGI_FindData_t *out) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    char rel[GAL_BGI_PATH_MAX];
    char dir_rel[GAL_BGI_PATH_MAX];
    char pat[260];
    if (!ctx || !pattern || !out || !normalize_game_rel(ctx, pattern, rel, sizeof(rel)) || !rel[0]) {
        return NULL;
    }
    char *slash = strrchr(rel, '/');
    if (slash) {
        *slash = '\0';
        snprintf(dir_rel, sizeof(dir_rel), "%s", rel);
        snprintf(pat, sizeof(pat), "%s", slash + 1);
    } else {
        dir_rel[0] = '\0';
        snprintf(pat, sizeof(pat), "%s", rel);
    }

    GalBGIFind *find = (GalBGIFind *)calloc(1, sizeof(GalBGIFind));
    if (!find) return NULL;
    char pat_sjis[260];
    Sjis_FromUtf8(pat, pat_sjis, sizeof(pat_sjis));

    char save_dir_resolved[GAL_BGI_PATH_MAX];
    if (ctx->save_dir[0] && resolve_existing_icase(ctx->save_dir, dir_rel, save_dir_resolved, sizeof(save_dir_resolved))) {
        collect_find_dir(save_dir_resolved, pat_sjis, find);
    }
    const char *base = ctx->active_game_dir[0] ? ctx->active_game_dir : ctx->game_root;
    char game_dir_resolved[GAL_BGI_PATH_MAX];
    if (base[0] && resolve_existing_icase(base, dir_rel, game_dir_resolved, sizeof(game_dir_resolved))) {
        collect_find_dir(game_dir_resolved, pat_sjis, find);
    }

    if (find->count == 0) {
        free(find->names);
        free(find->attrs);
        free(find);
        return NULL;
    }
    out->attrs = find->attrs[0];
    snprintf(out->name, sizeof(out->name), "%s", find->names[0]);
    find->index = 1;
    return find;
}

static int host_files_find_next(void *user, void *handle, OpenBGI_FindData_t *out) {
    (void)user;
    GalBGIFind *find = (GalBGIFind *)handle;
    if (!find || !out || find->index >= find->count) {
        return 0;
    }
    out->attrs = find->attrs[find->index];
    snprintf(out->name, sizeof(out->name), "%s", find->names[find->index]);
    ++find->index;
    return 1;
}

static void host_files_find_close(void *user, void *handle) {
    (void)user;
    GalBGIFind *find = (GalBGIFind *)handle;
    if (!find) return;
    for (size_t i = 0; i < find->count; ++i) {
        free(find->names[i]);
    }
    free(find->names);
    free(find->attrs);
    free(find);
}

static int host_files_set_current_dir(void *user, const char *dir) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    char rel[GAL_BGI_PATH_MAX];
    char resolved[GAL_BGI_PATH_MAX];
    if (!normalize_game_rel(ctx, dir, rel, sizeof(rel))) {
        return 0;
    }
    if (!rel[0]) {
        ctx->cwd_rel[0] = '\0';
        return 1;
    }
    if (!resolve_game_read_path(ctx, dir, resolved, sizeof(resolved)) || !path_is_dir(resolved)) {
        return 0;
    }
    snprintf(ctx->cwd_rel, sizeof(ctx->cwd_rel), "%s", rel);
    return 1;
}

static void host_files_exe_dir(void *user, char *buf, size_t n) {
    (void)user;
    snprintf(buf, n, "C:\\");
}

static uint32_t host_files_drive_type(void *user, const char *root) {
    (void)user;
    return (root && (root[0] | 32) == 'c') ? OPENBGI_DRIVE_FIXED : OPENBGI_DRIVE_NO_ROOT;
}

static uint32_t host_files_logical_drives(void *user, char *buf, uint32_t n) {
    (void)user;
    if (buf && n >= 5) {
        memcpy(buf, "C:\\\0", 5);
        return 4;
    }
    return 0;
}

static int host_files_volume_ready(void *user, const char *root) {
    (void)user;
    return root && (root[0] | 32) == 'c';
}

static void *host_files_native_open(void *user, const char *path, int mode) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    FILE *fp = NULL;
    if (!ctx || !path) {
        return NULL;
    }
    if (mode == OPENBGI_OPEN_READ) {
        if (path_is_dir(path)) return NULL;
        fp = fopen(path, "rb");
    } else if (mode == OPENBGI_OPEN_CREATE) {
        if (!has_prefix_icase(path, ctx->save_dir) && !has_prefix_icase(path, ctx->cache_dir)) {
            return NULL;
        }
        ensure_parent_dir(path);
        fp = fopen(path, "w+b");
    } else if (mode == OPENBGI_OPEN_WRITE) {
        if (!has_prefix_icase(path, ctx->save_dir) && !has_prefix_icase(path, ctx->cache_dir)) {
            return NULL;
        }
        ensure_parent_dir(path);
        fp = fopen(path, "r+b");
        if (!fp) fp = fopen(path, "w+b");
    }
    if (!fp) return NULL;
    GalBGIStream *s = (GalBGIStream *)calloc(1, sizeof(GalBGIStream));
    if (!s) {
        fclose(fp);
        return NULL;
    }
    s->fp = fp;
    return s;
}

static int host_files_native_stat(void *user, const char *path, OpenBGI_NativeStat_t *out) {
    (void)user;
    struct stat st;
    if (!path || !path[0] || stat(path, &st) != 0) {
        return OPENBGI_NATIVE_NONE;
    }
    if (out) {
        out->size = S_ISREG(st.st_mode) && st.st_size > 0 ? (uint64_t)st.st_size : 0;
        out->mtime = (int64_t)st.st_mtime * 1000LL;
    }
    return S_ISDIR(st.st_mode) ? OPENBGI_NATIVE_DIR : OPENBGI_NATIVE_FILE;
}

static int host_files_native_mkdir(void *user, const char *path) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    if (!ctx || !path) return 0;
    if (path_is_dir(path)) return 1;
    if (!has_prefix_icase(path, ctx->save_dir) && !has_prefix_icase(path, ctx->cache_dir)) {
        return 0;
    }
    return ensure_dir_recursive(path);
}

static int host_files_native_remove(void *user, const char *path) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    if (!ctx || !path) return 0;
    if (!has_prefix_icase(path, ctx->save_dir) && !has_prefix_icase(path, ctx->cache_dir)) {
        return 0;
    }
    return unlink(path) == 0 ? 1 : 0;
}

static int host_files_native_list(void *user, const char *dir, void (*fn)(void *ctx, const char *name, int isDir), void *cb_ctx) {
    (void)user;
    DIR *d = dir ? opendir(dir) : NULL;
    if (!d) return -1;
    int count = 0;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) {
            continue;
        }
        char full[GAL_BGI_PATH_MAX];
        struct stat st;
        snprintf(full, sizeof(full), "%s/%s", dir, ent->d_name);
        int is_dir = (stat(full, &st) == 0 && S_ISDIR(st.st_mode)) ? 1 : 0;
        if (fn) fn(cb_ctx, ent->d_name, is_dir);
        ++count;
    }
    closedir(d);
    return count;
}

static void host_files_native_abs(void *user, const char *path, char *out, size_t n) {
    (void)user;
    if (!path || !out || n == 0) return;
    char tmp[GAL_BGI_PATH_MAX];
    if (realpath(path, tmp) != NULL) {
        snprintf(out, n, "%s", tmp);
    } else {
        snprintf(out, n, "%s", path);
    }
}

static void host_files_identity_str(void *user, const char *in, char *out, size_t n) {
    (void)user;
    if (out && n > 0) {
        snprintf(out, n, "%s", in ? in : "");
    }
}

static void host_files_game_dir(void *user, char *buf, size_t n) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    const char *dir = (ctx && ctx->active_game_dir[0]) ? ctx->active_game_dir : (ctx ? ctx->game_root : "");
    ensure_trailing_slash(dir, buf, n);
}

static int host_files_set_game_dir(void *user, const char *dir) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    if (!ctx || !dir || !path_is_dir(dir)) {
        return 0;
    }
    snprintf(ctx->active_game_dir, sizeof(ctx->active_game_dir), "%s", dir);
    trim_trailing_slash(ctx->active_game_dir);
    ctx->cwd_rel[0] = '\0';
    return 1;
}

static void host_files_user_data_dir(void *user, char *buf, size_t n) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    if (!ctx || !ctx->save_dir[0]) {
        if (buf && n > 0) buf[0] = '\0';
        return;
    }
    ensure_dir_recursive(ctx->save_dir);
    ensure_trailing_slash(ctx->save_dir, buf, n);
}

static void host_files_binary_dir(void *user, char *buf, size_t n) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    const char *dir = (ctx && ctx->cache_dir[0]) ? ctx->cache_dir : (ctx ? ctx->save_dir : "");
    ensure_trailing_slash(dir, buf, n);
}

static int host_files_native_writable(void *user, const char *path) {
    GalBGIContext *ctx = (GalBGIContext *)user;
    if (!ctx || !path) return 0;
    return (has_prefix_icase(path, ctx->save_dir) || has_prefix_icase(path, ctx->cache_dir)) ? 1 : 0;
}

/* ---- OpenBGI FFmpeg Movie Decoder forwarding ---- */
static void *host_movie_open(void *user, const OpenBGI_MovieFile_t *file, const char *path, int w, int h, int audio, OpenBGI_MovieInfo_t *info) {
    (void)user;
    (void)path;
    return OpenBGI_FfMovieOpen(file, w, h, audio, info);
}

static int32_t host_movie_frames(void *user, void *movie, int *ended) {
    (void)user;
    return OpenBGI_FfMovieFrames(movie, ended);
}

static int host_movie_take(void *user, void *movie, int32_t index, uint8_t *out) {
    (void)user;
    return OpenBGI_FfMovieTake(movie, index, out);
}

static int host_movie_samples(void *user, void *movie, int16_t *out, int frames, int *ended) {
    (void)user;
    return OpenBGI_FfMovieSamples(movie, out, frames, ended);
}

static void host_movie_close(void *user, void *movie) {
    (void)user;
    OpenBGI_FfMovieClose(movie);
}

/* ---- OpenBGI machine info ---- */
static void host_memory_status(void *user, OpenBGI_MemoryStatus_t *out) {
    (void)user;
    if (!out) return;
    out->loadPercent = 25;
    out->totalPhys = 1024u * 1024u * 1024u;
    out->availPhys = 512u * 1024u * 1024u;
    out->totalPageFile = 2u * 1024u * 1024u * 1024u;
    out->availPageFile = 1024u * 1024u * 1024u;
    out->totalVirtual = 2u * 1024u * 1024u * 1024u;
    out->availVirtual = 1024u * 1024u * 1024u;
}

static const OpenBGI_FontFiles_t g_bgi_font_files = {
    .size = sizeof(OpenBGI_FontFiles_t),
    .find = host_font_find,
    .findChar = host_font_find_char,
    .family = host_font_family,
    .families = NULL,
    .added = NULL
};

static const OpenBGI_Files_t g_bgi_files = {
    .size = sizeof(OpenBGI_Files_t),
    .open = host_files_open,
    .close = host_files_close,
    .read = host_files_read,
    .write = host_files_write,
    .seek = host_files_seek,
    .length = host_files_length,
    .getTime = host_files_get_time,
    .setTime = NULL,
    .attrs = host_files_attrs,
    .setAttrs = NULL,
    .remove = host_files_remove,
    .move = host_files_move,
    .copy = host_files_copy,
    .makeDir = host_files_make_dir,
    .removeDir = host_files_remove_dir,
    .findFirst = host_files_find_first,
    .findNext = host_files_find_next,
    .findClose = host_files_find_close,
    .setCurrentDir = host_files_set_current_dir,
    .exeDir = host_files_exe_dir,
    .driveType = host_files_drive_type,
    .logicalDrives = host_files_logical_drives,
    .volumeReady = host_files_volume_ready,
    .mediaPresent = NULL,
    .specialFolder = NULL,
    .windowsDir = NULL,
    .nativeSep = '/',
    .nativeSjis = 0,
    .nativeOpen = host_files_native_open,
    .nativeStat = host_files_native_stat,
    .nativeMkdir = host_files_native_mkdir,
    .nativeRemove = host_files_native_remove,
    .nativeList = host_files_native_list,
    .nativeAbsolute = host_files_native_abs,
    .toUtf8 = host_files_identity_str,
    .fromUtf8 = host_files_identity_str,
    .gameDir = host_files_game_dir,
    .setGameDir = host_files_set_game_dir,
    .userDataDir = host_files_user_data_dir,
    .binaryDir = host_files_binary_dir,
    .nativeWritable = host_files_native_writable
};

static const OpenBGI_MovieDecoder_t g_bgi_movie_decoder = {
    .size = sizeof(OpenBGI_MovieDecoder_t),
    .open = host_movie_open,
    .frames = host_movie_frames,
    .take = host_movie_take,
    .samples = host_movie_samples,
    .close = host_movie_close
};

static const OpenBGI_Machine_t g_bgi_machine = {
    .size = sizeof(OpenBGI_Machine_t),
    .cpuid = NULL,
    .readTsc = NULL,
    .cpuCount = NULL,
    .memoryStatus = host_memory_status,
    .memoryStatusEx = NULL,
    .computerName = NULL,
    .userName = NULL,
    .version = NULL,
    .uiLanguage = NULL,
    .displayAdapter = NULL,
    .audioAvailable = NULL
};

static void fill_host_table(GalBGIContext *ctx, OpenBGI_Host_t *host) {
    memset(host, 0, sizeof(*host));
    host->size = sizeof(OpenBGI_Host_t);
    host->api = OPENBGI_API_VERSION;
    host->user = ctx;
    host->ticksMs = host_ticks_ms;
    host->perfNs = host_perf_ns;
    host->localTime = host_local_time;
    host->fontFiles = &g_bgi_font_files;
    host->caps = OPENBGI_CAP_MESSAGES;
    host->files = &g_bgi_files;
    host->textEncoding = host_text_encoding;
    host->machine = &g_bgi_machine;
    host->movieDecoder = &g_bgi_movie_decoder;
}

static void answer_pending_requests(GalBGIContext *ctx) {
    if (!ctx || !ctx->engine) return;
    OpenBGI_Request_t q;
    memset(&q, 0, sizeof(q));
    q.size = sizeof(q);
    while (OpenBGI_NextRequest(ctx->engine, &q)) {
        int answer = 0;
        if (q.kind == OPENBGI_ASK_MESSAGE) {
            uint32_t buttons = q.u.message.flags & 0xfu;
            int second = (q.u.message.flags & OPENBGI_MB_DEFBUTTON2) != 0;
            if (q.u.message.text && q.u.message.text[0]) {
                char text_utf8[1024];
                Sjis_ToUtf8(q.u.message.text, text_utf8, sizeof(text_utf8), ctx->script_utf8);
                bgi_log(ctx, GAL_LOG_INFO, "OpenBGI message box: %s", text_utf8);
            }
            if (buttons == OPENBGI_MB_YESNO) {
                answer = second ? OPENBGI_IDNO : OPENBGI_IDYES;
            } else if (buttons == OPENBGI_MB_RETRYCANCEL || (buttons == OPENBGI_MB_OKCANCEL && second)) {
                answer = OPENBGI_IDCANCEL;
            } else {
                answer = OPENBGI_IDOK;
            }
        }
        OpenBGI_Answer(ctx->engine, q.id, answer);
        memset(&q, 0, sizeof(q));
        q.size = sizeof(q);
    }
}

static bool convert_openbgi_frame_bgra(GalBGIContext *ctx, const OpenBGI_Frame_t *f) {
    if (!ctx || !f || !f->pixels || f->width <= 0 || f->height <= 0 || f->pitch <= 0) {
        return false;
    }
    const uint32_t w = (uint32_t)f->width;
    const uint32_t h = (uint32_t)f->height;
    const size_t needed = (size_t)w * (size_t)h * 4u;

    pthread_mutex_lock(&ctx->frame_mutex);
    if (needed > ctx->frame_cap) {
        uint8_t *grown = (uint8_t *)realloc(ctx->frame_bgra, needed);
        if (!grown) {
            pthread_mutex_unlock(&ctx->frame_mutex);
            return false;
        }
        ctx->frame_bgra = grown;
        ctx->frame_cap = needed;
    }
    if (f->bpp == 16) {
        for (uint32_t y = 0; y < h; ++y) {
            const uint8_t *src = f->pixels + (size_t)y * (size_t)f->pitch;
            uint8_t *dst = ctx->frame_bgra + (size_t)y * (size_t)w * 4u;
            for (uint32_t x = 0; x < w; ++x) {
                uint16_t v = (uint16_t)(src[x * 2] | ((uint16_t)src[x * 2 + 1] << 8));
                uint8_t r = (uint8_t)(((v >> 10) & 31u) * 255u / 31u);
                uint8_t g = (uint8_t)(((v >> 5) & 31u) * 255u / 31u);
                uint8_t b = (uint8_t)((v & 31u) * 255u / 31u);
                dst[x * 4 + 0] = b;
                dst[x * 4 + 1] = g;
                dst[x * 4 + 2] = r;
                dst[x * 4 + 3] = 0xFF;
            }
        }
    } else {
        for (uint32_t y = 0; y < h; ++y) {
            const uint8_t *src = f->pixels + (size_t)y * (size_t)f->pitch;
            uint8_t *dst = ctx->frame_bgra + (size_t)y * (size_t)w * 4u;
            for (uint32_t x = 0; x < w; ++x) {
                dst[x * 4 + 0] = src[x * 4 + 0];
                dst[x * 4 + 1] = src[x * 4 + 1];
                dst[x * 4 + 2] = src[x * 4 + 2];
                dst[x * 4 + 3] = 0xFF;
            }
        }
    }
    ctx->width = w;
    ctx->height = h;
    ctx->frame_dirty = true;
    pthread_mutex_unlock(&ctx->frame_mutex);
    return true;
}

static bool init_selftest_surface(GalBGIContext *ctx, uint32_t w, uint32_t h) {
    size_t needed = (size_t)w * (size_t)h * 4u;
    pthread_mutex_lock(&ctx->frame_mutex);
    if (needed > ctx->frame_cap) {
        uint8_t *grown = (uint8_t *)realloc(ctx->frame_bgra, needed);
        if (!grown) {
            pthread_mutex_unlock(&ctx->frame_mutex);
            return false;
        }
        ctx->frame_bgra = grown;
        ctx->frame_cap = needed;
    }
    for (uint32_t y = 0; y < h; ++y) {
        uint8_t *row = ctx->frame_bgra + (size_t)y * (size_t)w * 4u;
        for (uint32_t x = 0; x < w; ++x) {
            uint8_t r = (uint8_t)(28 + (x * 160u) / w);
            uint8_t g = (uint8_t)(38 + (y * 140u) / h);
            uint8_t b = 136;
            row[x * 4 + 0] = b;
            row[x * 4 + 1] = g;
            row[x * 4 + 2] = r;
            row[x * 4 + 3] = 0xFF;
        }
    }
    ctx->width = w;
    ctx->height = h;
    ctx->frame_dirty = true;
    pthread_mutex_unlock(&ctx->frame_mutex);
    return true;
}

/* ---- GalCoreABI vtable implementation ---- */
static gal_result_t bgi_init(const gal_core_init_config_t *config, void **out_core_ctx) {
    if (!config || !out_core_ctx) {
        return GAL_ERR_INVALID_ARG;
    }
    GalBGIContext *ctx = (GalBGIContext *)calloc(1, sizeof(GalBGIContext));
    if (!ctx) {
        return GAL_ERR_NO_MEMORY;
    }
    ctx->config = *config;
    ctx->text_hook_enabled = true;
    ctx->audio_lead_ms = 60;
    pthread_mutex_init(&ctx->frame_mutex, NULL);
    clock_gettime(CLOCK_MONOTONIC, &ctx->start_ts);

    if (config->save_dir_path && config->save_dir_path[0]) {
        snprintf(ctx->save_dir, sizeof(ctx->save_dir), "%s", config->save_dir_path);
        trim_trailing_slash(ctx->save_dir);
    } else {
        snprintf(ctx->save_dir, sizeof(ctx->save_dir), "/tmp/galnexus_bgi_saves");
    }
    if (config->cache_dir_path && config->cache_dir_path[0]) {
        snprintf(ctx->cache_dir, sizeof(ctx->cache_dir), "%s", config->cache_dir_path);
        trim_trailing_slash(ctx->cache_dir);
    } else {
        snprintf(ctx->cache_dir, sizeof(ctx->cache_dir), "%s", ctx->save_dir);
    }
    ensure_dir_recursive(ctx->save_dir);
    ensure_dir_recursive(ctx->cache_dir);

    *out_core_ctx = ctx;
    return GAL_OK;
}

static gal_result_t bgi_load_game(void *core_ctx, const gal_game_launch_params_t *params) {
    GalBGIContext *ctx = (GalBGIContext *)core_ctx;
    if (!ctx || !params || !params->game_root_path || !params->game_root_path[0]) {
        return GAL_ERR_INVALID_ARG;
    }
    ctx->params = *params;
    snprintf(ctx->game_root, sizeof(ctx->game_root), "%s", params->game_root_path);
    trim_trailing_slash(ctx->game_root);
    snprintf(ctx->active_game_dir, sizeof(ctx->active_game_dir), "%s", ctx->game_root);
    if (params->custom_font_path && params->custom_font_path[0]) {
        snprintf(ctx->custom_font, sizeof(ctx->custom_font), "%s", params->custom_font_path);
    }

    uint32_t api_ver = OpenBGI_ApiVersion();
    const char *ff_ver = OpenBGI_FfMovieVersion();
    if ((api_ver >> 16) != OPENBGI_API_MAJOR || !ff_ver) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "OpenBGI ABI or ffmovie verification failed");
        return GAL_ERR_ABI_MISMATCH;
    }

    OpenBGI_Host_t host;
    fill_host_table(ctx, &host);

    if (strcmp(ctx->game_root, "__selftest__") == 0) {
        ctx->selftest_mode = true;
        OpenBGI_t *test_eng = OpenBGI_New(&host);
        if (!test_eng) {
            snprintf(ctx->last_error, sizeof(ctx->last_error), "OpenBGI_New returned NULL in __selftest__");
            return GAL_ERR_RUNTIME_FAULT;
        }
        OpenBGI_SetAudioLead(test_eng, ctx->audio_lead_ms);
        int16_t pcm_probe[256];
        memset(pcm_probe, 0, sizeof(pcm_probe));
        (void)OpenBGI_AudioRead(test_eng, pcm_probe, 128);
        ctx->engine = test_eng;
        if (!init_selftest_surface(ctx, 640, 480)) {
            snprintf(ctx->last_error, sizeof(ctx->last_error), "OpenBGI __selftest__ surface allocation failed");
            return GAL_ERR_NO_MEMORY;
        }
        ctx->loaded = true;
        bgi_emit_text_hook(ctx, "OpenBGI", "OpenBGI C99 Core Ready");
        bgi_log(ctx, GAL_LOG_INFO, "OpenBGI __selftest__ passed (API v%u.%u, %s)",
                api_ver >> 16, api_ver & 0xffffu, ff_ver);
        return GAL_OK;
    }

    if (!path_is_dir(ctx->game_root) && !path_is_file(ctx->game_root)) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "OpenBGI game root missing: %s", ctx->game_root);
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    ctx->engine = OpenBGI_New(&host);
    if (!ctx->engine) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "OpenBGI_New failed");
        return GAL_ERR_RUNTIME_FAULT;
    }
    OpenBGI_SetAudioLead(ctx->engine, ctx->audio_lead_ms);

    const char *target = (params->entry_file_path && params->entry_file_path[0]) ? params->entry_file_path : ctx->game_root;
    char cmd[GAL_BGI_PATH_MAX + 8];
    snprintf(cmd, sizeof(cmd), "\"%s\"", target);

    int start_rc = OpenBGI_Start(ctx->engine, cmd);
    answer_pending_requests(ctx);
    ctx->loaded = true;
    ctx->started = (start_rc == OPENBGI_RUNNING);
    if (!ctx->started) {
        snprintf(ctx->last_error, sizeof(ctx->last_error), "OpenBGI_Start could not start game at %s", target);
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    bgi_log(ctx, GAL_LOG_INFO, "OpenBGI loaded cleanly (%s, FFmpeg=%s)", target, ff_ver);
    return GAL_OK;
}

static gal_result_t bgi_frame_step(void *core_ctx, double delta_seconds) {
    (void)delta_seconds;
    GalBGIContext *ctx = (GalBGIContext *)core_ctx;
    if (!ctx || !ctx->loaded) {
        return GAL_ERR_NOT_INITIALIZED;
    }
    if (ctx->selftest_mode) {
        pthread_mutex_lock(&ctx->frame_mutex);
        ctx->frame_dirty = true;
        pthread_mutex_unlock(&ctx->frame_mutex);
        return GAL_OK;
    }
    if (!ctx->engine || !ctx->started) {
        return GAL_OK;
    }

    answer_pending_requests(ctx);
    OpenBGI_Frame_t frame;
    memset(&frame, 0, sizeof(frame));
    frame.size = sizeof(frame);

    int rc = OpenBGI_RunFrame(ctx->engine, &frame);
    answer_pending_requests(ctx);
    OpenBGI_PumpEvents(ctx->engine);
    OpenBGI_RunAudio(ctx->engine);

    if (frame.pixels && frame.width > 0 && frame.height > 0 &&
        (frame.changes != 0 || frame.presented || ctx->width == 0)) {
        convert_openbgi_frame_bgra(ctx, &frame);
    }
    if (rc != OPENBGI_RUNNING) {
        ctx->started = false;
    }
    return GAL_OK;
}

static gal_result_t bgi_send_input(void *core_ctx, const gal_input_event_t *event) {
    GalBGIContext *ctx = (GalBGIContext *)core_ctx;
    if (!ctx || !ctx->loaded || !event) {
        return GAL_ERR_INVALID_ARG;
    }
    if (ctx->selftest_mode || !ctx->engine || !ctx->started) {
        return GAL_OK;
    }

    int px = (int)lroundf(event->x);
    int py = (int)lroundf(event->y);
    switch (event->type) {
    case GAL_INPUT_POINTER_DOWN:
        OpenBGI_Pointer(ctx->engine, px, py);
        OpenBGI_Button(ctx->engine, OPENBGI_BUTTON_LEFT, 1, px, py, 0);
        break;
    case GAL_INPUT_POINTER_MOVE:
        OpenBGI_Pointer(ctx->engine, px, py);
        break;
    case GAL_INPUT_POINTER_UP:
        OpenBGI_Button(ctx->engine, OPENBGI_BUTTON_LEFT, 0, px, py, 0);
        break;
    case GAL_INPUT_KEY_DOWN:
        OpenBGI_Key(ctx->engine, (int)event->key_code, 1, 0);
        break;
    case GAL_INPUT_KEY_UP:
        OpenBGI_Key(ctx->engine, (int)event->key_code, 0, 0);
        break;
    case GAL_INPUT_ACTION:
        switch (event->action) {
        case GAL_ACTION_CONFIRM:
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_CONFIRM, 1);
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_CONFIRM, 0);
            break;
        case GAL_ACTION_CANCEL_MENU:
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_CANCEL, 1);
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_CANCEL, 0);
            break;
        case GAL_ACTION_BACKLOG:
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_BACKLOG, 1);
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_BACKLOG, 0);
            break;
        case GAL_ACTION_SKIP_HOLD_START:
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_SKIP, 1);
            break;
        case GAL_ACTION_SKIP_HOLD_END:
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_SKIP, 0);
            break;
        case GAL_ACTION_DPAD_UP:
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_UP, 1);
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_UP, 0);
            break;
        case GAL_ACTION_DPAD_DOWN:
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_DOWN, 1);
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_DOWN, 0);
            break;
        case GAL_ACTION_DPAD_LEFT:
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_LEFT, 1);
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_LEFT, 0);
            break;
        case GAL_ACTION_DPAD_RIGHT:
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_RIGHT, 1);
            OpenBGI_Action(ctx->engine, OPENBGI_ACTION_RIGHT, 0);
            break;
        default:
            break;
        }
        break;
    default:
        break;
    }
    return GAL_OK;
}

static gal_result_t bgi_get_video_surface(void *core_ctx, gal_video_surface_t *out_surface) {
    GalBGIContext *ctx = (GalBGIContext *)core_ctx;
    if (!ctx || !out_surface) {
        return GAL_ERR_INVALID_ARG;
    }
    pthread_mutex_lock(&ctx->frame_mutex);
    out_surface->backend = GAL_SURFACE_BACKEND_SOFTWARE_BUFFER;
    out_surface->pixel_format = GAL_PIXEL_FORMAT_BGRA8888;
    out_surface->width = ctx->width;
    out_surface->height = ctx->height;
    out_surface->stride_bytes = ctx->width * 4u;
    out_surface->pixel_buffer = ctx->frame_bgra;
    out_surface->metal_texture_handle = NULL;
    out_surface->frame_dirty = ctx->frame_dirty;
    ctx->frame_dirty = false;
    pthread_mutex_unlock(&ctx->frame_mutex);
    return GAL_OK;
}

static uint32_t bgi_audio_callback(void *core_ctx, float *out_interleaved_pcm, uint32_t frame_count, uint32_t sample_rate, uint32_t channels) {
    GalBGIContext *ctx = (GalBGIContext *)core_ctx;
    if (!ctx || !out_interleaved_pcm || frame_count == 0) {
        return 0;
    }
    if (channels == 0) channels = 2;
    if (sample_rate == 0) sample_rate = OPENBGI_AUDIO_RATE;

    if (!ctx->engine) {
        memset(out_interleaved_pcm, 0, (size_t)frame_count * channels * sizeof(float));
        return frame_count;
    }

    uint32_t src_frames = (uint32_t)(((uint64_t)frame_count * OPENBGI_AUDIO_RATE + sample_rate - 1) / sample_rate) + 1u;
    if (src_frames > 8192u) src_frames = 8192u;
    int16_t s16_buf[8192 * 2];
    int got = OpenBGI_AudioRead(ctx->engine, s16_buf, (int)src_frames);
    if (got <= 0) {
        memset(out_interleaved_pcm, 0, (size_t)frame_count * channels * sizeof(float));
        return frame_count;
    }

    const double step = (double)OPENBGI_AUDIO_RATE / (double)sample_rate;
    for (uint32_t i = 0; i < frame_count; ++i) {
        double pos = (double)i * step;
        uint32_t idx0 = (uint32_t)pos;
        if (idx0 >= (uint32_t)got) idx0 = (uint32_t)got - 1u;
        uint32_t idx1 = (idx0 + 1u < (uint32_t)got) ? (idx0 + 1u) : idx0;
        float frac = (float)(pos - (double)idx0);

        float l0 = (float)s16_buf[idx0 * 2 + 0] / 32768.0f;
        float r0 = (float)s16_buf[idx0 * 2 + 1] / 32768.0f;
        float l1 = (float)s16_buf[idx1 * 2 + 0] / 32768.0f;
        float r1 = (float)s16_buf[idx1 * 2 + 1] / 32768.0f;
        float l = l0 + (l1 - l0) * frac;
        float r = r0 + (r1 - r0) * frac;

        if (channels == 1) {
            out_interleaved_pcm[i] = 0.5f * (l + r);
        } else {
            out_interleaved_pcm[i * channels + 0] = l;
            out_interleaved_pcm[i * channels + 1] = r;
            for (uint32_t c = 2; c < channels; ++c) {
                out_interleaved_pcm[i * channels + c] = 0.0f;
            }
        }
    }
    return frame_count;
}

static gal_result_t bgi_save_state(void *core_ctx, uint32_t slot, const char *state_path) {
    (void)slot;
    GalBGIContext *ctx = (GalBGIContext *)core_ctx;
    if (!ctx || !ctx->loaded || !state_path || !state_path[0]) {
        return GAL_ERR_INVALID_ARG;
    }
    /* OpenBGI persists saves natively via OpenBGI_Files_t into save_dir. Write marker metadata for UI slot tracking. */
    FILE *fp = fopen(state_path, "wb");
    if (!fp) {
        return GAL_ERR_IO;
    }
    fprintf(fp, "OPENBGI_STATE=1\nSAVE_DIR=%s\n", ctx->save_dir);
    fclose(fp);
    if (ctx->config.save_notify_cb) {
        ctx->config.save_notify_cb(slot, state_path, ctx->config.host_userdata);
    }
    return GAL_OK;
}

static gal_result_t bgi_load_state(void *core_ctx, uint32_t slot, const char *state_path) {
    (void)slot;
    GalBGIContext *ctx = (GalBGIContext *)core_ctx;
    if (!ctx || !ctx->loaded || !state_path || !state_path[0]) {
        return GAL_ERR_INVALID_ARG;
    }
    if (!path_is_file(state_path)) {
        return GAL_ERR_IO;
    }
    return GAL_OK;
}

static void bgi_notify_memory_pressure(void *core_ctx, gal_memory_pressure_t level) {
    GalBGIContext *ctx = (GalBGIContext *)core_ctx;
    if (ctx && level == GAL_MEM_PRESSURE_CRITICAL) {
        bgi_log(ctx, GAL_LOG_WARN, "OpenBGI received critical memory pressure notification");
    }
}

static void bgi_notify_jit_state_changed(void *core_ctx, bool jit_available, bool jit_enabled, uint32_t cache_limit_mb) {
    (void)core_ctx;
    (void)jit_available;
    (void)jit_enabled;
    (void)cache_limit_mb;
}

static void bgi_set_text_hook_enabled(void *core_ctx, bool enabled) {
    GalBGIContext *ctx = (GalBGIContext *)core_ctx;
    if (ctx) {
        ctx->text_hook_enabled = enabled;
    }
}

static void bgi_set_encoding_override(void *core_ctx, const char *encoding_name) {
    GalBGIContext *ctx = (GalBGIContext *)core_ctx;
    if (!ctx || !encoding_name) return;
    if (strcasecmp(encoding_name, "UTF-8") == 0 || strcasecmp(encoding_name, "utf8") == 0) {
        ctx->script_utf8 = 1;
    } else if (strcasecmp(encoding_name, "Shift-JIS") == 0 || strcasecmp(encoding_name, "CP932") == 0) {
        ctx->script_utf8 = 0;
    }
}

static const char *bgi_get_last_error(void *core_ctx) {
    GalBGIContext *ctx = (GalBGIContext *)core_ctx;
    return (ctx && ctx->last_error[0]) ? ctx->last_error : NULL;
}

static void bgi_teardown(void *core_ctx) {
    GalBGIContext *ctx = (GalBGIContext *)core_ctx;
    if (!ctx) return;
    if (ctx->engine) {
        if (ctx->started) {
            OpenBGI_Stop(ctx->engine);
            answer_pending_requests(ctx);
        }
        OpenBGI_Delete(ctx->engine);
        ctx->engine = NULL;
    }
    pthread_mutex_lock(&ctx->frame_mutex);
    free(ctx->frame_bgra);
    ctx->frame_bgra = NULL;
    ctx->frame_cap = 0;
    pthread_mutex_unlock(&ctx->frame_mutex);
    pthread_mutex_destroy(&ctx->frame_mutex);
    free(ctx);
}

static const gal_core_vtable_t g_bgi_vtable = {
    .abi_version = GAL_CORE_ABI_VERSION,
    .descriptor = {
        .core_id = "galnexus.ethornell",
        .display_name = "OpenBGI (BGI / Ethornell)",
        .version = OPENBGI_VERSION,
        .license_spdx = "GPL-2.0-only",
        .engine_id = GAL_ENGINE_BGI_ETHORNELL,
        .supported_jit_backend = GAL_JIT_BACKEND_NONE,
        .supports_savestates = true,
        .supports_text_hook = true
    },
    .init = bgi_init,
    .load_game = bgi_load_game,
    .frame_step = bgi_frame_step,
    .send_input = bgi_send_input,
    .get_video_surface = bgi_get_video_surface,
    .audio_callback = bgi_audio_callback,
    .save_state = bgi_save_state,
    .load_state = bgi_load_state,
    .notify_memory_pressure = bgi_notify_memory_pressure,
    .notify_jit_state_changed = bgi_notify_jit_state_changed,
    .set_text_hook_enabled = bgi_set_text_hook_enabled,
    .set_encoding_override = bgi_set_encoding_override,
    .get_last_error = bgi_get_last_error,
    .teardown = bgi_teardown
};

GAL_API gal_result_t gal_core_bgi_register(void) {
    return gal_core_register_vtable(&g_bgi_vtable);
}
