#ifndef GAL_NATIVE_CORES_H
#define GAL_NATIVE_CORES_H

#include "gal_core_abi.h"

#ifdef __cplusplus
extern "C" {
#endif

GAL_API gal_result_t gal_core_ons_register(void);
GAL_API gal_result_t gal_core_vnds_register(void);
GAL_API gal_result_t gal_core_kirikiri_register(void);
GAL_API gal_result_t gal_core_renpy_register(void);
GAL_API gal_result_t gal_core_avg32_register(void);
GAL_API gal_result_t gal_core_reallive_register(void);
GAL_API gal_result_t gal_core_xsystem35_register(void);
GAL_API gal_result_t gal_core_easyrpg_register(void);
GAL_API gal_result_t gal_core_xsystem4_register(void);
GAL_API gal_result_t gal_core_mkxpz_register(void);
GAL_API gal_result_t gal_core_bgi_register(void);
GAL_API gal_result_t gal_core_catsystem2_register(void);
GAL_API gal_result_t gal_core_artemis_register(void);
GAL_API gal_result_t gal_core_siglus_register(void);
GAL_API gal_result_t gal_core_yuris_register(void);
GAL_API gal_result_t gal_core_win32_register(void);
GAL_API gal_result_t gal_core_droid_register(void);

#ifdef __cplusplus
}
#endif

#endif /* GAL_NATIVE_CORES_H */
