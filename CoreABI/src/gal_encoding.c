#include "gal_encoding.h"

#include <ctype.h>
#include <stdio.h>
#include <string.h>
#include <uchardet.h>

static bool gal_ascii_iequals(const char *a, const char *b) {
    if (!a || !b) {
        return false;
    }
    while (*a && *b) {
        if (tolower((unsigned char)*a) != tolower((unsigned char)*b)) {
            return false;
        }
        ++a;
        ++b;
    }
    return *a == '\0' && *b == '\0';
}

static bool gal_is_pure_ascii(const uint8_t *data, size_t len) {
    for (size_t i = 0; i < len; ++i) {
        if (data[i] >= 0x80u) {
            return false;
        }
    }
    return true;
}

static bool gal_is_valid_utf8(const uint8_t *data, size_t len, bool *out_saw_multibyte) {
    bool multibyte = false;
    size_t i = 0;
    while (i < len) {
        uint8_t b = data[i];
        if (b <= 0x7Fu) {
            ++i;
            continue;
        }
        multibyte = true;
        if (b >= 0xC2u && b <= 0xDFu) {
            if (i + 1 >= len || (data[i + 1] & 0xC0u) != 0x80u) {
                return false;
            }
            i += 2;
        } else if (b >= 0xE0u && b <= 0xEFu) {
            if (i + 2 >= len) {
                return false;
            }
            uint8_t b1 = data[i + 1];
            uint8_t b2 = data[i + 2];
            if ((b1 & 0xC0u) != 0x80u || (b2 & 0xC0u) != 0x80u) {
                return false;
            }
            if (b == 0xE0u && b1 < 0xA0u) {
                return false;
            }
            if (b == 0xEDu && b1 >= 0xA0u) {
                return false;
            }
            i += 3;
        } else if (b >= 0xF0u && b <= 0xF4u) {
            if (i + 3 >= len) {
                return false;
            }
            uint8_t b1 = data[i + 1];
            uint8_t b2 = data[i + 2];
            uint8_t b3 = data[i + 3];
            if ((b1 & 0xC0u) != 0x80u || (b2 & 0xC0u) != 0x80u || (b3 & 0xC0u) != 0x80u) {
                return false;
            }
            if (b == 0xF0u && b1 < 0x90u) {
                return false;
            }
            if (b == 0xF4u && b1 > 0x8Fu) {
                return false;
            }
            i += 4;
        } else {
            return false;
        }
    }
    if (out_saw_multibyte) {
        *out_saw_multibyte = multibyte;
    }
    return true;
}

static gal_encoding_id_t gal_heuristic_cjk(const uint8_t *data, size_t len, float *out_conf) {
    int sjis_score = 0;
    int gbk_score = 0;
    int big5_score = 0;
    bool sjis_valid = true;

    size_t i = 0;
    while (i < len) {
        uint8_t b = data[i];
        if (b < 0x80u) {
            ++i;
            continue;
        }
        /* Half-width katakana in Shift-JIS */
        if (b >= 0xA1u && b <= 0xDFu) {
            if (i + 1 < len && data[i + 1] >= 0xA1u && data[i + 1] <= 0xFEu) {
                /* Could also be GBK/Big5 double-byte; check range below */
                if (b >= 0xB0u && b <= 0xF7u) {
                    gbk_score += 2;
                }
                if (b >= 0xA4u && b <= 0xC6u) {
                    big5_score += 1;
                }
                i += 2;
            } else {
                sjis_score += 2;
                ++i;
            }
            continue;
        }
        if (((b >= 0x81u && b <= 0x9Fu) || (b >= 0xE0u && b <= 0xFCu)) && i + 1 < len) {
            uint8_t b2 = data[i + 1];
            if ((b2 >= 0x40u && b2 <= 0x7Eu) || (b2 >= 0x80u && b2 <= 0xFCu)) {
                /* Strong Shift-JIS kana / punctuation bands: 0x81, 0x82, 0x83 */
                if (b == 0x82u && b2 >= 0x9Fu && b2 <= 0xF1u) {
                    sjis_score += 6;
                } else if (b == 0x83u && b2 >= 0x40u && b2 <= 0x96u) {
                    sjis_score += 6;
                } else if (b == 0x81u && b2 >= 0x40u && b2 <= 0xACu) {
                    sjis_score += 4;
                } else if (b >= 0x81u && b <= 0x9Fu) {
                    sjis_score += 3;
                } else {
                    sjis_score += 1;
                }
            } else {
                sjis_valid = false;
            }
            if (b >= 0xB0u && b <= 0xF7u && b2 >= 0xA1u && b2 <= 0xFEu) {
                gbk_score += 3;
            }
            if (b >= 0xA4u && b <= 0xF9u && ((b2 >= 0x40u && b2 <= 0x7Eu) || (b2 >= 0xA1u && b2 <= 0xFEu))) {
                big5_score += 2;
            }
            i += 2;
            continue;
        }
        sjis_valid = false;
        ++i;
    }

    if (sjis_valid && sjis_score >= gbk_score && sjis_score >= big5_score && sjis_score > 0) {
        if (out_conf) *out_conf = 0.80f;
        return GAL_ENC_SHIFT_JIS;
    }
    if (gbk_score >= big5_score && gbk_score > 0) {
        if (out_conf) *out_conf = 0.78f;
        return GAL_ENC_GB18030;
    }
    if (big5_score > 0) {
        if (out_conf) *out_conf = 0.72f;
        return GAL_ENC_BIG5;
    }
    if (out_conf) *out_conf = 0.50f;
    return GAL_ENC_SHIFT_JIS;
}

static gal_encoding_id_t gal_map_uchardet_name(const char *name) {
    if (!name || name[0] == '\0') {
        return GAL_ENC_UNKNOWN;
    }
    if (gal_ascii_iequals(name, "UTF-8")) {
        return GAL_ENC_UTF8;
    }
    if (gal_ascii_iequals(name, "UTF-16LE")) {
        return GAL_ENC_UTF16_LE;
    }
    if (gal_ascii_iequals(name, "UTF-16BE")) {
        return GAL_ENC_UTF16_BE;
    }
    if (gal_ascii_iequals(name, "SHIFT_JIS") || gal_ascii_iequals(name, "CP932")) {
        return GAL_ENC_SHIFT_JIS;
    }
    if (gal_ascii_iequals(name, "GB18030") || gal_ascii_iequals(name, "GBK") || gal_ascii_iequals(name, "GB2312")) {
        return GAL_ENC_GB18030;
    }
    if (gal_ascii_iequals(name, "BIG5")) {
        return GAL_ENC_BIG5;
    }
    if (gal_ascii_iequals(name, "EUC-JP")) {
        return GAL_ENC_EUC_JP;
    }
    if (gal_ascii_iequals(name, "ASCII")) {
        return GAL_ENC_ASCII;
    }
    return GAL_ENC_UNKNOWN;
}

GAL_API void gal_encoding_detect(const uint8_t *data, size_t length, gal_encoding_result_t *out_result) {
    if (!out_result) {
        return;
    }
    memset(out_result, 0, sizeof(*out_result));
    if (!data || length == 0) {
        out_result->encoding = GAL_ENC_UTF8;
        out_result->confidence = 1.0f;
        snprintf(out_result->raw_charset, sizeof(out_result->raw_charset), "UTF-8");
        return;
    }

    /* 1. BOM checks */
    if (length >= 3 && data[0] == 0xEFu && data[1] == 0xBBu && data[2] == 0xBFu) {
        out_result->encoding = GAL_ENC_UTF8;
        out_result->confidence = 1.0f;
        snprintf(out_result->raw_charset, sizeof(out_result->raw_charset), "UTF-8-BOM");
        return;
    }
    if (length >= 2 && data[0] == 0xFFu && data[1] == 0xFEu) {
        out_result->encoding = GAL_ENC_UTF16_LE;
        out_result->confidence = 1.0f;
        snprintf(out_result->raw_charset, sizeof(out_result->raw_charset), "UTF-16LE");
        return;
    }
    if (length >= 2 && data[0] == 0xFEu && data[1] == 0xFFu) {
        out_result->encoding = GAL_ENC_UTF16_BE;
        out_result->confidence = 1.0f;
        snprintf(out_result->raw_charset, sizeof(out_result->raw_charset), "UTF-16BE");
        return;
    }

    /* 2. Pure ASCII */
    if (gal_is_pure_ascii(data, length)) {
        out_result->encoding = GAL_ENC_ASCII;
        out_result->confidence = 1.0f;
        snprintf(out_result->raw_charset, sizeof(out_result->raw_charset), "ASCII");
        return;
    }

    /* 3. Strict UTF-8 validation (multi-byte valid sequences are overwhelmingly UTF-8) */
    bool saw_multibyte = false;
    if (gal_is_valid_utf8(data, length, &saw_multibyte) && saw_multibyte) {
        out_result->encoding = GAL_ENC_UTF8;
        out_result->confidence = 0.96f;
        snprintf(out_result->raw_charset, sizeof(out_result->raw_charset), "UTF-8");
        return;
    }

    /* 4. uchardet statistical detector */
    uchardet_t ud = uchardet_new();
    if (ud) {
        uchardet_handle_data(ud, (const char *)data, length);
        uchardet_data_end(ud);
        const char *cs = uchardet_get_charset(ud);
        gal_encoding_id_t mapped = gal_map_uchardet_name(cs);
        if (mapped != GAL_ENC_UNKNOWN) {
            out_result->encoding = mapped;
            out_result->confidence = 0.88f;
            snprintf(out_result->raw_charset, sizeof(out_result->raw_charset), "%s", cs);
            uchardet_delete(ud);
            return;
        }
        uchardet_delete(ud);
    }

    /* 5. CJK short-string / legacy game script heuristic fallback */
    float hconf = 0.5f;
    out_result->encoding = gal_heuristic_cjk(data, length, &hconf);
    out_result->confidence = hconf;
    switch (out_result->encoding) {
        case GAL_ENC_SHIFT_JIS:
            snprintf(out_result->raw_charset, sizeof(out_result->raw_charset), "SHIFT_JIS");
            break;
        case GAL_ENC_GB18030:
            snprintf(out_result->raw_charset, sizeof(out_result->raw_charset), "GB18030");
            break;
        case GAL_ENC_BIG5:
            snprintf(out_result->raw_charset, sizeof(out_result->raw_charset), "BIG5");
            break;
        default:
            snprintf(out_result->raw_charset, sizeof(out_result->raw_charset), "UNKNOWN");
            break;
    }
}
