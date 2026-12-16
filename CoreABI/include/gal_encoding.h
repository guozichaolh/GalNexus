#ifndef GAL_ENCODING_H
#define GAL_ENCODING_H

#include "gal_core_abi.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum gal_encoding_id {
    GAL_ENC_UNKNOWN = 0,
    GAL_ENC_UTF8 = 1,
    GAL_ENC_UTF16_LE = 2,
    GAL_ENC_UTF16_BE = 3,
    GAL_ENC_SHIFT_JIS = 4,
    GAL_ENC_GB18030 = 5,
    GAL_ENC_BIG5 = 6,
    GAL_ENC_EUC_JP = 7,
    GAL_ENC_ASCII = 8
} gal_encoding_id_t;

typedef struct gal_encoding_result {
    gal_encoding_id_t encoding;
    float confidence;
    char raw_charset[64];
} gal_encoding_result_t;

/*
 * Detects text encoding using BOM, strict UTF-8 validation, uchardet statistical
 * analysis, and Japanese/Chinese byte-distribution heuristics.
 */
GAL_API void gal_encoding_detect(const uint8_t *data, size_t length, gal_encoding_result_t *out_result);

#ifdef __cplusplus
}
#endif

#endif /* GAL_ENCODING_H */
