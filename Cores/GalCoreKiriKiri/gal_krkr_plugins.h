#ifndef GAL_KRKR_PLUGINS_H
#define GAL_KRKR_PLUGINS_H

#include "gal_core_abi.h"

#include <cstdint>
#include <string>

void gal_krkr_set_runtime_paths(
    const std::string &gameRoot,
    const std::string &saveDir,
    const std::string &cacheDir,
    gal_log_callback_t logCb,
    void *hostUserdata
);

void gal_krkr_configure_xp3_filter(
    const std::string &gameRoot,
    const std::string &saveDir,
    bool jitEnabled,
    uint32_t jitCacheLimitMB
);

void gal_krkr_update_xp3_jit(bool jitEnabled, uint32_t jitCacheLimitMB);
void gal_krkr_shutdown_xp3_filter(void);

void gal_krkr_register_wave_decoders(void);
void gal_krkr_unregister_wave_decoders(void);

void gal_krkr_video_stop_all(void);
void gal_krkr_plugins_reset_all(void);

#endif /* GAL_KRKR_PLUGINS_H */
