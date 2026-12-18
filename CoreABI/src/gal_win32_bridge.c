#include "gal_win32_bridge.h"

#include <pthread.h>
#include <stdio.h>
#include <string.h>

static pthread_mutex_t g_win32_bridge_mutex = PTHREAD_MUTEX_INITIALIZER;
static gal_win32_krkr_plugin_loader_fn g_krkr_loader_fn = NULL;
static gal_win32_krkr_plugin_reset_fn g_krkr_reset_fn = NULL;
static void *g_krkr_bridge_userdata = NULL;

GAL_API void gal_win32_register_krkr_plugin_bridge(
    gal_win32_krkr_plugin_loader_fn loader_fn,
    gal_win32_krkr_plugin_reset_fn reset_fn,
    void *userdata
) {
    pthread_mutex_lock(&g_win32_bridge_mutex);
    g_krkr_loader_fn = loader_fn;
    g_krkr_reset_fn = reset_fn;
    g_krkr_bridge_userdata = userdata;
    pthread_mutex_unlock(&g_win32_bridge_mutex);
}

GAL_API bool gal_win32_try_load_krkr_plugin(
    const char *game_root_path,
    const char *dll_path,
    const char *plugin_name,
    gal_win32_krkr_plugin_result_t *out_result
) {
    gal_win32_krkr_plugin_result_t local_res;
    memset(&local_res, 0, sizeof(local_res));

    if (!dll_path || dll_path[0] == '\0') {
        snprintf(local_res.diagnostic, sizeof(local_res.diagnostic), "missing dll_path");
        if (out_result) {
            *out_result = local_res;
        }
        return false;
    }

    pthread_mutex_lock(&g_win32_bridge_mutex);
    gal_win32_krkr_plugin_loader_fn fn = g_krkr_loader_fn;
    void *userdata = g_krkr_bridge_userdata;
    pthread_mutex_unlock(&g_win32_bridge_mutex);

    if (!fn) {
        snprintf(local_res.diagnostic, sizeof(local_res.diagnostic), "GalWin32Core bridge not registered");
        if (out_result) {
            *out_result = local_res;
        }
        return false;
    }

    bool ok = fn(game_root_path ? game_root_path : "", dll_path, plugin_name ? plugin_name : "", &local_res, userdata);
    if (out_result) {
        *out_result = local_res;
    }
    return ok;
}

GAL_API void gal_win32_reset_krkr_plugins(void) {
    pthread_mutex_lock(&g_win32_bridge_mutex);
    gal_win32_krkr_plugin_reset_fn fn = g_krkr_reset_fn;
    void *userdata = g_krkr_bridge_userdata;
    pthread_mutex_unlock(&g_win32_bridge_mutex);

    if (fn) {
        fn(userdata);
    }
}
