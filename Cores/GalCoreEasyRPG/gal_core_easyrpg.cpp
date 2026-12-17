#include "gal_core_abi.h"
#include "gal_native_cores.h"

#include "libretro.h"

#include "lcf/ldb/reader.h"
#include "lcf/lmt/reader.h"
#include "lcf/lmu/reader.h"
#include "lcf/rpg/database.h"
#include "lcf/rpg/map.h"
#include "lcf/rpg/mapinfo.h"
#include "lcf/rpg/treemap.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cctype>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <sys/stat.h>
#include <vector>

namespace {

constexpr uint32_t kEasyRPGAudioCapacityFrames = 16384;

struct EasyRPGCoreState {
    gal_core_init_config_t config{};
    std::string rootDir;
    std::string saveDir;
    std::string cacheDir;
    std::string lastError;

    bool loaded = false;
    bool shutdownRequested = false;

    std::mutex frameMutex;
    std::vector<uint8_t> frameBGRA;
    uint32_t width = 320;
    uint32_t height = 240;
    bool frameDirty = false;

    std::mutex audioMutex;
    std::vector<float> audioRing;
    uint32_t audioReadPos = 0;
    uint32_t audioWritePos = 0;
    uint32_t audioFramesAvail = 0;

    std::mutex inputMutex;
    std::array<int16_t, 16> joypad{};
    bool pointerPressed = false;
    int16_t pointerX = 0;
    int16_t pointerY = 0;

    retro_audio_callback audioCallback{};
    retro_frame_time_callback frameTimeCallback{};
    bool audioEnabled = false;
};

static std::mutex g_easyrpg_host_mutex;
static EasyRPGCoreState *g_active_easyrpg = nullptr;

static bool file_exists(const std::string &path) {
    struct stat st{};
    return !path.empty() && ::stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

static bool dir_exists(const std::string &path) {
    struct stat st{};
    return !path.empty() && ::stat(path.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

static bool contains_icase(const char *haystack, const char *needle) {
    if (!haystack || !needle || needle[0] == '\0') return false;
    std::string h(haystack), n(needle);
    for (char &c : h) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    for (char &c : n) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return h.find(n) != std::string::npos;
}

static void easyrpg_log(EasyRPGCoreState *st, gal_log_level_t lvl, const std::string &msg) {
    if (st && st->config.log_cb) {
        st->config.log_cb(lvl, "galnexus.easyrpg", msg.c_str(), st->config.host_userdata);
    }
}

static void retro_log_bridge(enum retro_log_level level, const char *fmt, ...) {
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);

    size_t len = std::strlen(buf);
    while (len > 0 && (buf[len - 1] == '\n' || buf[len - 1] == '\r')) {
        buf[--len] = '\0';
    }

    gal_log_level_t glvl = GAL_LOG_INFO;
    if (level == RETRO_LOG_DEBUG) glvl = GAL_LOG_DEBUG;
    else if (level == RETRO_LOG_WARN) glvl = GAL_LOG_WARN;
    else if (level == RETRO_LOG_ERROR) glvl = GAL_LOG_ERROR;

    std::lock_guard<std::mutex> lk(g_easyrpg_host_mutex);
    if (g_active_easyrpg) {
        easyrpg_log(g_active_easyrpg, glvl, buf);
    }
}

static bool retro_environment_cb(unsigned cmd, void *data) {
    std::lock_guard<std::mutex> lk(g_easyrpg_host_mutex);
    EasyRPGCoreState *st = g_active_easyrpg;

    switch (cmd) {
    case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
    case RETRO_ENVIRONMENT_SET_VARIABLES:
        return true;

    case RETRO_ENVIRONMENT_GET_VARIABLE: {
        if (!data) return false;
        auto *var = static_cast<struct retro_variable *>(data);
        var->value = "Disabled";
        return true;
    }

    case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
        if (data) *static_cast<bool *>(data) = false;
        return true;

    case RETRO_ENVIRONMENT_GET_CAN_DUPE:
        if (data) *static_cast<bool *>(data) = true;
        return true;

    case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
        if (!data) return false;
        auto fmt = *static_cast<enum retro_pixel_format *>(data);
        return fmt == RETRO_PIXEL_FORMAT_XRGB8888;
    }

    case RETRO_ENVIRONMENT_SET_GEOMETRY: {
        if (!st || !data) return true;
        const auto *geom = static_cast<const struct retro_game_geometry *>(data);
        if (geom->base_width > 0 && geom->base_height > 0) {
            std::lock_guard<std::mutex> flk(st->frameMutex);
            st->width = geom->base_width;
            st->height = geom->base_height;
        }
        return true;
    }

    case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
        if (data) {
            *static_cast<const char **>(data) = (st && !st->cacheDir.empty()) ? st->cacheDir.c_str() : "/tmp";
        }
        return true;

    case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
        if (data) {
            *static_cast<const char **>(data) = (st && !st->saveDir.empty()) ? st->saveDir.c_str() : "/tmp";
        }
        return true;

    case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
        if (data) {
            static_cast<struct retro_log_callback *>(data)->log = retro_log_bridge;
        }
        return true;

    case RETRO_ENVIRONMENT_SET_AUDIO_CALLBACK:
        if (st && data) {
            st->audioCallback = *static_cast<const struct retro_audio_callback *>(data);
        }
        return true;

    case RETRO_ENVIRONMENT_SET_FRAME_TIME_CALLBACK:
        if (st && data) {
            st->frameTimeCallback = *static_cast<const struct retro_frame_time_callback *>(data);
        }
        return true;

    case RETRO_ENVIRONMENT_SHUTDOWN:
        if (st) {
            st->shutdownRequested = true;
        }
        return true;

    default:
        return false;
    }
}

static void retro_video_refresh_cb(const void *data, unsigned width, unsigned height, size_t pitch) {
    if (!data || width == 0 || height == 0) return;
    std::lock_guard<std::mutex> lk(g_easyrpg_host_mutex);
    EasyRPGCoreState *st = g_active_easyrpg;
    if (!st) return;

    std::lock_guard<std::mutex> flk(st->frameMutex);
    const size_t dstRowBytes = static_cast<size_t>(width) * 4u;
    const size_t totalBytes = dstRowBytes * static_cast<size_t>(height);
    if (st->frameBGRA.size() != totalBytes) {
        st->frameBGRA.resize(totalBytes);
    }

    const uint8_t *srcBase = static_cast<const uint8_t *>(data);
    for (unsigned y = 0; y < height; ++y) {
        const uint8_t *srcRow = srcBase + static_cast<size_t>(y) * pitch;
        uint8_t *dstRow = st->frameBGRA.data() + static_cast<size_t>(y) * dstRowBytes;
        for (unsigned x = 0; x < width; ++x) {
            // EasyRPG libretro outputs XRGB8888 (little-endian B, G, R, X); force opaque alpha for Metal
            dstRow[x * 4 + 0] = srcRow[x * 4 + 0];
            dstRow[x * 4 + 1] = srcRow[x * 4 + 1];
            dstRow[x * 4 + 2] = srcRow[x * 4 + 2];
            dstRow[x * 4 + 3] = 0xFF;
        }
    }
    st->width = width;
    st->height = height;
    st->frameDirty = true;
}

static void retro_audio_sample_cb(int16_t left, int16_t right) {
    (void)left;
    (void)right;
}

static size_t retro_audio_batch_cb(const int16_t *data, size_t frames) {
    if (!data || frames == 0) return frames;
    std::lock_guard<std::mutex> lk(g_easyrpg_host_mutex);
    EasyRPGCoreState *st = g_active_easyrpg;
    if (!st) return frames;

    std::lock_guard<std::mutex> alk(st->audioMutex);
    if (st->audioRing.size() != kEasyRPGAudioCapacityFrames * 2) {
        st->audioRing.assign(kEasyRPGAudioCapacityFrames * 2, 0.0f);
        st->audioReadPos = 0;
        st->audioWritePos = 0;
        st->audioFramesAvail = 0;
    }

    for (size_t i = 0; i < frames; ++i) {
        if (st->audioFramesAvail >= kEasyRPGAudioCapacityFrames) {
            st->audioReadPos = (st->audioReadPos + 1) % kEasyRPGAudioCapacityFrames;
            st->audioFramesAvail--;
        }
        uint32_t idx = st->audioWritePos * 2;
        st->audioRing[idx + 0] = static_cast<float>(data[i * 2 + 0]) / 32768.0f;
        st->audioRing[idx + 1] = static_cast<float>(data[i * 2 + 1]) / 32768.0f;
        st->audioWritePos = (st->audioWritePos + 1) % kEasyRPGAudioCapacityFrames;
        st->audioFramesAvail++;
    }
    return frames;
}

static void retro_input_poll_cb(void) {}

static int16_t retro_input_state_cb(unsigned port, unsigned device, unsigned index, unsigned id) {
    (void)index;
    if (port != 0) return 0;
    std::lock_guard<std::mutex> lk(g_easyrpg_host_mutex);
    EasyRPGCoreState *st = g_active_easyrpg;
    if (!st) return 0;

    std::lock_guard<std::mutex> ilk(st->inputMutex);
    if (device == RETRO_DEVICE_JOYPAD && id < st->joypad.size()) {
        return st->joypad[id];
    }
    if (device == RETRO_DEVICE_POINTER) {
        if (id == RETRO_DEVICE_ID_POINTER_X) return st->pointerX;
        if (id == RETRO_DEVICE_ID_POINTER_Y) return st->pointerY;
        if (id == RETRO_DEVICE_ID_POINTER_PRESSED) return st->pointerPressed ? 1 : 0;
    }
    return 0;
}

static bool write_selftest_rpg2k_project(const std::string &dir, std::string &outLdbPath) {
    ::mkdir(dir.c_str(), 0755);

    const std::string iniPath = dir + "/RPG_RT.ini";
    FILE *iniF = std::fopen(iniPath.c_str(), "wb");
    if (!iniF) return false;
    std::fputs("[RPG_RT]\nGameTitle=GalNexusEasyRPGTest\nMapEditMode=2\nMapEditZoom=0\n", iniF);
    std::fclose(iniF);

    lcf::rpg::Database db;
    db.actors.emplace_back();
    db.actors[0].ID = 1;
    db.actors[0].name = "Sakura";
    db.chipsets.emplace_back();
    db.chipsets[0].ID = 1;
    db.terrains.emplace_back();
    db.terrains[0].ID = 1;
    db.system.party = {1};

    outLdbPath = dir + "/RPG_RT.ldb";
    if (!lcf::LDB_Reader::Save(outLdbPath, db, "UTF-8")) {
        return false;
    }

    lcf::rpg::TreeMap tmap;
    lcf::rpg::MapInfo rootInfo;
    rootInfo.ID = 0;
    rootInfo.type = lcf::rpg::TreeMap::MapType_root;
    lcf::rpg::MapInfo map1;
    map1.ID = 1;
    map1.parent_map = 0;
    map1.type = lcf::rpg::TreeMap::MapType_map;
    tmap.maps.push_back(rootInfo);
    tmap.maps.push_back(map1);
    tmap.tree_order = {0, 1};
    tmap.start.party_map_id = 1;
    tmap.start.party_x = 1;
    tmap.start.party_y = 1;

    if (!lcf::LMT_Reader::Save(dir + "/RPG_RT.lmt", tmap, lcf::EngineVersion::e2k, "UTF-8")) {
        return false;
    }

    lcf::rpg::Map map;
    map.chipset_id = 1;
    map.width = 20;
    map.height = 15;
    map.lower_layer.assign(300, 0);
    map.upper_layer.assign(300, 10000);
    if (!lcf::LMU_Reader::Save(dir + "/Map0001.lmu", map, lcf::EngineVersion::e2k, "UTF-8")) {
        return false;
    }
    return true;
}

static std::string resolve_easyrpg_launch_path(const std::string &root) {
    if (file_exists(root)) return root;
    const char *candidates[] = {"RPG_RT.ldb", "rpg_rt.ldb", "RPG_RT.ldb.easyrpg", "RPG_RT.ini"};
    for (const char *name : candidates) {
        std::string p = root + "/" + name;
        if (file_exists(p)) return p;
    }
    return root;
}

static gal_result_t easyrpg_init(const gal_core_init_config_t *config, void **out_ctx) {
    if (!config || !out_ctx) return GAL_ERR_INVALID_ARG;
    if (config->abi_version != GAL_CORE_ABI_VERSION) return GAL_ERR_ABI_MISMATCH;

    auto *st = new EasyRPGCoreState();
    st->config = *config;
    st->saveDir = config->save_dir_path ? config->save_dir_path : "/tmp";
    st->cacheDir = config->cache_dir_path ? config->cache_dir_path : "/tmp";
    st->audioRing.assign(kEasyRPGAudioCapacityFrames * 2, 0.0f);
    *out_ctx = st;
    easyrpg_log(st, GAL_LOG_INFO, "Initialized GalCoreEasyRPG (EasyRPG Player 0.8.1.1 + liblcf 0.8.1)");
    return GAL_OK;
}

static gal_result_t easyrpg_load_game(void *ctx, const gal_game_launch_params_t *params) {
    if (!ctx || !params || !params->game_root_path) return GAL_ERR_INVALID_ARG;
    auto *st = static_cast<EasyRPGCoreState *>(ctx);

    {
        std::lock_guard<std::mutex> lk(g_easyrpg_host_mutex);
        if (g_active_easyrpg != nullptr && g_active_easyrpg != st) {
            st->lastError = "同一时刻仅允许运行一个 EasyRPG 实例";
            return GAL_ERR_ALREADY_INITIALIZED;
        }
        g_active_easyrpg = st;
    }

    st->rootDir = params->game_root_path;
    st->shutdownRequested = false;
    std::string contentPath;

    const bool is_selftest = contains_icase(params->entry_file_path, "selftest") ||
                             std::strcmp(params->game_root_path, "__selftest__") == 0;
    if (is_selftest) {
        std::string projDir = st->cacheDir + "/easyrpg_selftest_proj";
        if (!write_selftest_rpg2k_project(projDir, contentPath)) {
            std::lock_guard<std::mutex> lk(g_easyrpg_host_mutex);
            if (g_active_easyrpg == st) g_active_easyrpg = nullptr;
            st->lastError = "生成 EasyRPG 测试工程失败";
            return GAL_ERR_IO;
        }
    } else {
        if (!dir_exists(st->rootDir) && !file_exists(st->rootDir)) {
            std::lock_guard<std::mutex> lk(g_easyrpg_host_mutex);
            if (g_active_easyrpg == st) g_active_easyrpg = nullptr;
            st->lastError = std::string("EasyRPG 路径不存在: ") + st->rootDir;
            return GAL_ERR_IO;
        }
        contentPath = resolve_easyrpg_launch_path(st->rootDir);
    }

    retro_set_environment(retro_environment_cb);
    retro_set_video_refresh(retro_video_refresh_cb);
    retro_set_audio_sample(retro_audio_sample_cb);
    retro_set_audio_sample_batch(retro_audio_batch_cb);
    retro_set_input_poll(retro_input_poll_cb);
    retro_set_input_state(retro_input_state_cb);
    retro_init();

    struct retro_game_info info{};
    info.path = contentPath.c_str();
    if (!retro_load_game(&info)) {
        retro_deinit();
        std::lock_guard<std::mutex> lk(g_easyrpg_host_mutex);
        if (g_active_easyrpg == st) g_active_easyrpg = nullptr;
        st->lastError = "EasyRPG 加载游戏工程失败（缺少有效的 RPG_RT.ldb / RPG_RT.lmt）";
        return GAL_ERR_GAME_LOAD_FAILED;
    }

    if (st->audioCallback.set_state) {
        st->audioCallback.set_state(true);
        st->audioEnabled = true;
    }

    st->loaded = true;
    // Step initial frame so framebuffer dimensions & first frame are immediately available
    if (st->frameTimeCallback.callback) {
        st->frameTimeCallback.callback(16667);
    }
    retro_run();
    if (st->audioCallback.callback) {
        st->audioCallback.callback();
    }
    return GAL_OK;
}

static gal_result_t easyrpg_frame_step(void *ctx, double delta_seconds) {
    if (!ctx) return GAL_ERR_INVALID_ARG;
    auto *st = static_cast<EasyRPGCoreState *>(ctx);
    if (!st->loaded) return GAL_ERR_NOT_INITIALIZED;
    if (st->shutdownRequested) return GAL_ERR_CANCELLED;

    retro_usec_t usec = static_cast<retro_usec_t>(std::max(1000.0, delta_seconds * 1e6));
    if (st->frameTimeCallback.callback) {
        st->frameTimeCallback.callback(usec);
    }
    retro_run();
    if (st->audioCallback.callback) {
        st->audioCallback.callback();
    }
    return st->shutdownRequested ? GAL_ERR_CANCELLED : GAL_OK;
}

static gal_result_t easyrpg_send_input(void *ctx, const gal_input_event_t *event) {
    if (!ctx || !event) return GAL_ERR_INVALID_ARG;
    auto *st = static_cast<EasyRPGCoreState *>(ctx);
    std::lock_guard<std::mutex> ilk(st->inputMutex);

    switch (event->type) {
    case GAL_INPUT_POINTER_DOWN:
    case GAL_INPUT_POINTER_MOVE:
    case GAL_INPUT_POINTER_UP:
        st->pointerX = static_cast<int16_t>((std::max(0.0f, std::min(1.0f, event->x)) * 2.0f - 1.0f) * 32767.0f);
        st->pointerY = static_cast<int16_t>((std::max(0.0f, std::min(1.0f, event->y)) * 2.0f - 1.0f) * 32767.0f);
        if (event->type == GAL_INPUT_POINTER_DOWN) {
            st->pointerPressed = true;
            st->joypad[event->pointer_id == 2 ? RETRO_DEVICE_ID_JOYPAD_B : RETRO_DEVICE_ID_JOYPAD_A] = 1;
        } else if (event->type == GAL_INPUT_POINTER_UP) {
            st->pointerPressed = false;
            st->joypad[RETRO_DEVICE_ID_JOYPAD_A] = 0;
            st->joypad[RETRO_DEVICE_ID_JOYPAD_B] = 0;
        }
        return GAL_OK;

    case GAL_INPUT_ACTION:
        switch (event->action) {
        case GAL_ACTION_CONFIRM:
            st->joypad[RETRO_DEVICE_ID_JOYPAD_A] = 1;
            break;
        case GAL_ACTION_CANCEL_MENU:
            st->joypad[RETRO_DEVICE_ID_JOYPAD_B] = 1;
            break;
        case GAL_ACTION_SKIP_HOLD_START:
            st->joypad[RETRO_DEVICE_ID_JOYPAD_Y] = 1;
            break;
        case GAL_ACTION_SKIP_HOLD_END:
            st->joypad[RETRO_DEVICE_ID_JOYPAD_Y] = 0;
            break;
        case GAL_ACTION_DPAD_UP:
            st->joypad[RETRO_DEVICE_ID_JOYPAD_UP] = 1;
            break;
        case GAL_ACTION_DPAD_DOWN:
            st->joypad[RETRO_DEVICE_ID_JOYPAD_DOWN] = 1;
            break;
        case GAL_ACTION_DPAD_LEFT:
            st->joypad[RETRO_DEVICE_ID_JOYPAD_LEFT] = 1;
            break;
        case GAL_ACTION_DPAD_RIGHT:
            st->joypad[RETRO_DEVICE_ID_JOYPAD_RIGHT] = 1;
            break;
        default:
            break;
        }
        return GAL_OK;

    case GAL_INPUT_KEY_DOWN:
    case GAL_INPUT_KEY_UP: {
        int16_t val = (event->type == GAL_INPUT_KEY_DOWN) ? 1 : 0;
        switch (event->key_code) {
        case 0x40000052: st->joypad[RETRO_DEVICE_ID_JOYPAD_UP] = val; break;
        case 0x40000051: st->joypad[RETRO_DEVICE_ID_JOYPAD_DOWN] = val; break;
        case 0x40000050: st->joypad[RETRO_DEVICE_ID_JOYPAD_LEFT] = val; break;
        case 0x4000004F: st->joypad[RETRO_DEVICE_ID_JOYPAD_RIGHT] = val; break;
        case 13: st->joypad[RETRO_DEVICE_ID_JOYPAD_A] = val; break;
        case 27: st->joypad[RETRO_DEVICE_ID_JOYPAD_B] = val; break;
        case 0x400000E1: st->joypad[RETRO_DEVICE_ID_JOYPAD_Y] = val; break;
        default: break;
        }
        return GAL_OK;
    }

    default:
        return GAL_ERR_INVALID_ARG;
    }
}

static gal_result_t easyrpg_get_video_surface(void *ctx, gal_video_surface_t *out_surface) {
    if (!ctx || !out_surface) return GAL_ERR_INVALID_ARG;
    auto *st = static_cast<EasyRPGCoreState *>(ctx);
    std::lock_guard<std::mutex> flk(st->frameMutex);
    out_surface->backend = GAL_SURFACE_BACKEND_SOFTWARE_BUFFER;
    out_surface->pixel_format = GAL_PIXEL_FORMAT_BGRA8888;
    out_surface->width = st->width;
    out_surface->height = st->height;
    out_surface->stride_bytes = st->width * 4;
    out_surface->pixel_buffer = st->frameBGRA.empty() ? nullptr : st->frameBGRA.data();
    out_surface->metal_texture_handle = nullptr;
    out_surface->frame_dirty = st->frameDirty;
    st->frameDirty = false;
    return GAL_OK;
}

static uint32_t easyrpg_audio_callback(void *ctx, float *out_pcm, uint32_t frames, uint32_t rate, uint32_t channels) {
    (void)rate;
    if (!ctx || !out_pcm || frames == 0 || channels == 0) return 0;
    auto *st = static_cast<EasyRPGCoreState *>(ctx);
    std::lock_guard<std::mutex> alk(st->audioMutex);
    uint32_t count = std::min(frames, st->audioFramesAvail);
    for (uint32_t i = 0; i < count; ++i) {
        uint32_t ridx = st->audioReadPos * 2;
        float l = st->audioRing[ridx + 0];
        float r = st->audioRing[ridx + 1];
        if (channels == 1) {
            out_pcm[i] = 0.5f * (l + r);
        } else {
            out_pcm[i * channels + 0] = l;
            out_pcm[i * channels + 1] = r;
            for (uint32_t c = 2; c < channels; ++c) out_pcm[i * channels + c] = 0.0f;
        }
        st->audioReadPos = (st->audioReadPos + 1) % kEasyRPGAudioCapacityFrames;
    }
    st->audioFramesAvail -= count;
    return count;
}

static const char *easyrpg_last_error(void *ctx) {
    if (!ctx) return nullptr;
    auto *st = static_cast<EasyRPGCoreState *>(ctx);
    return st->lastError.empty() ? nullptr : st->lastError.c_str();
}

static void easyrpg_teardown(void *ctx) {
    if (!ctx) return;
    auto *st = static_cast<EasyRPGCoreState *>(ctx);
    if (st->loaded) {
        if (st->audioCallback.set_state) {
            st->audioCallback.set_state(false);
        }
        retro_unload_game();
        retro_deinit();
        st->loaded = false;
    }
    {
        std::lock_guard<std::mutex> lk(g_easyrpg_host_mutex);
        if (g_active_easyrpg == st) {
            g_active_easyrpg = nullptr;
        }
    }
    delete st;
}

static const gal_core_vtable_t g_easyrpg_vtable = {
    GAL_CORE_ABI_VERSION,
    {
        "galnexus.easyrpg",
        "EasyRPG Player (RPG Maker 2000/2003)",
        "0.8.1.1",
        "GPL-3.0-or-later",
        GAL_ENGINE_RPGMAKER_2K_2K3,
        GAL_JIT_BACKEND_NONE,
        true,
        false
    },
    easyrpg_init,
    easyrpg_load_game,
    easyrpg_frame_step,
    easyrpg_send_input,
    easyrpg_get_video_surface,
    easyrpg_audio_callback,
    nullptr,
    nullptr,
    nullptr,
    nullptr,
    nullptr,
    nullptr,
    easyrpg_last_error,
    easyrpg_teardown
};

} // namespace

GAL_API gal_result_t gal_core_easyrpg_register(void) {
    return gal_core_register_vtable(&g_easyrpg_vtable);
}
