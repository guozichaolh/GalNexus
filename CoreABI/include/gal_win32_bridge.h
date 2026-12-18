#ifndef GAL_WIN32_BRIDGE_H
#define GAL_WIN32_BRIDGE_H

#include "gal_core_abi.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct gal_win32_krkr_plugin_result {
    bool loaded;
    bool v2link_succeeded;
    int32_t v2link_hr;
    uint32_t export_count;
    uint32_t queries_handled;
    char diagnostic[256];
} gal_win32_krkr_plugin_result_t;

typedef bool (*gal_win32_krkr_plugin_loader_fn)(
    const char *game_root_path,
    const char *dll_path,
    const char *plugin_name,
    gal_win32_krkr_plugin_result_t *out_result,
    void *userdata
);

typedef void (*gal_win32_krkr_plugin_reset_fn)(void *userdata);

GAL_API void gal_win32_register_krkr_plugin_bridge(
    gal_win32_krkr_plugin_loader_fn loader_fn,
    gal_win32_krkr_plugin_reset_fn reset_fn,
    void *userdata
);

GAL_API bool gal_win32_try_load_krkr_plugin(
    const char *game_root_path,
    const char *dll_path,
    const char *plugin_name,
    gal_win32_krkr_plugin_result_t *out_result
);

GAL_API void gal_win32_reset_krkr_plugins(void);

#ifdef __cplusplus
}
#endif

#endif /* GAL_WIN32_BRIDGE_H */
