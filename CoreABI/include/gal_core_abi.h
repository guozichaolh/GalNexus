#ifndef GAL_CORE_ABI_H
#define GAL_CORE_ABI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(__GNUC__) || defined(__clang__)
#define GAL_API __attribute__((visibility("default")))
#else
#define GAL_API
#endif

#define GAL_CORE_ABI_VERSION 0x00010000u

typedef enum gal_result {
    GAL_OK = 0,
    GAL_ERR_INVALID_ARG = -1,
    GAL_ERR_NOT_INITIALIZED = -2,
    GAL_ERR_ALREADY_INITIALIZED = -3,
    GAL_ERR_CORE_NOT_FOUND = -4,
    GAL_ERR_ABI_MISMATCH = -5,
    GAL_ERR_NO_MEMORY = -6,
    GAL_ERR_IO = -7,
    GAL_ERR_UNSUPPORTED = -8,
    GAL_ERR_CANCELLED = -9,
    GAL_ERR_GAME_LOAD_FAILED = -10,
    GAL_ERR_RUNTIME_FAULT = -11
} gal_result_t;

typedef enum gal_engine_id {
    GAL_ENGINE_UNKNOWN = 0,

    /* Camp A: HTML5 / Web */
    GAL_ENGINE_TYRANOSCRIPT = 100,
    GAL_ENGINE_RPGMAKER_MV = 101,
    GAL_ENGINE_RPGMAKER_MZ = 102,
    GAL_ENGINE_WEBGAL = 103,
    GAL_ENGINE_MONOGATARI = 104,
    GAL_ENGINE_TWINE = 105,
    GAL_ENGINE_LIGHTVN_WEB = 106,
    GAL_ENGINE_CONSTRUCT_HTML5 = 107,

    /* Camp B: Open-Source Cross-Platform Mainstream */
    GAL_ENGINE_ONSCRIPTER = 200,
    GAL_ENGINE_PONSCRIPTER = 201,
    GAL_ENGINE_KIRIKIRI2 = 202,
    GAL_ENGINE_KIRIKIRIZ = 203,
    GAL_ENGINE_RENPY = 204,
    GAL_ENGINE_VNDS = 205,

    /* Camp C: Classic Japanese Studio Engines */
    GAL_ENGINE_REALLIVE = 300,
    GAL_ENGINE_AVG32 = 301,
    GAL_ENGINE_ALICESOFT_SYS3 = 302,
    GAL_ENGINE_ALICESOFT_SYS4 = 303,

    /* Camp D: Native RPG / ADV */
    GAL_ENGINE_RPGMAKER_2K_2K3 = 400,
    GAL_ENGINE_RPGMAKER_XP_VX_VXA = 401,

    /* Camp E: Modern Commercial Reverse-Engineered Cores */
    GAL_ENGINE_ARTEMIS = 500,
    GAL_ENGINE_CATSYSTEM2 = 501,
    GAL_ENGINE_BGI_ETHORNELL = 502,
    GAL_ENGINE_SIGLUS = 503,
    GAL_ENGINE_YURIS = 504,

    /* Reserved Extension Slots */
    GAL_ENGINE_MAJIRO = 600,
    GAL_ENGINE_QLIE = 601,
    GAL_ENGINE_NEXAS = 602,
    GAL_ENGINE_ENTIS_GLS = 603,
    GAL_ENGINE_LUCA_SYSTEM = 604,
    GAL_ENGINE_ADVHD = 605,
    GAL_ENGINE_WOLF_RPG = 606,

    /* Tier 2 (Phase 7) & Tier 3 (Phase 8) Systemless Compatibility Targets */
    GAL_ENGINE_WINDOWS_PE = 700,
    GAL_ENGINE_ANDROID_UNITY = 800,
    GAL_ENGINE_ANDROID_GODOT = 801,
    GAL_ENGINE_ANDROID_NATIVE_APK = 802
} gal_engine_id_t;

typedef enum gal_jit_backend {
    GAL_JIT_BACKEND_NONE = 0,
    GAL_JIT_BACKEND_WKWEBVIEW_NATIVE = 1,
    GAL_JIT_BACKEND_LUAJIT = 2,
    GAL_JIT_BACKEND_RUBY_YJIT = 3,
    GAL_JIT_BACKEND_CPYTHON_JIT = 4,
    GAL_JIT_BACKEND_WAMR_FAST_JIT = 5,
    GAL_JIT_BACKEND_EXPERIMENTAL_X86 = 6,
    GAL_JIT_BACKEND_DROID_ARM_JIT = 7
} gal_jit_backend_t;

typedef enum gal_pixel_format {
    GAL_PIXEL_FORMAT_UNKNOWN = 0,
    GAL_PIXEL_FORMAT_RGBA8888 = 1,
    GAL_PIXEL_FORMAT_BGRA8888 = 2,
    GAL_PIXEL_FORMAT_METAL_TEXTURE = 3
} gal_pixel_format_t;

typedef enum gal_surface_backend {
    GAL_SURFACE_BACKEND_NONE = 0,
    GAL_SURFACE_BACKEND_SOFTWARE_BUFFER = 1,
    GAL_SURFACE_BACKEND_METAL_TEXTURE = 2,
    GAL_SURFACE_BACKEND_ANGLE_METAL = 3,
    GAL_SURFACE_BACKEND_WKWEBVIEW = 4
} gal_surface_backend_t;

typedef enum gal_input_type {
    GAL_INPUT_POINTER_DOWN = 1,
    GAL_INPUT_POINTER_MOVE = 2,
    GAL_INPUT_POINTER_UP = 3,
    GAL_INPUT_ACTION = 4,
    GAL_INPUT_KEY_DOWN = 5,
    GAL_INPUT_KEY_UP = 6
} gal_input_type_t;

typedef enum gal_action {
    GAL_ACTION_CONFIRM = 1,
    GAL_ACTION_CANCEL_MENU = 2,
    GAL_ACTION_BACKLOG = 3,
    GAL_ACTION_SKIP_HOLD_START = 4,
    GAL_ACTION_SKIP_HOLD_END = 5,
    GAL_ACTION_AUTO_TOGGLE = 6,
    GAL_ACTION_HIDE_UI_TOGGLE = 7,
    GAL_ACTION_FORCE_SKIP_VIDEO = 8,
    GAL_ACTION_QUICK_SAVE = 9,
    GAL_ACTION_QUICK_LOAD = 10,
    GAL_ACTION_DPAD_UP = 11,
    GAL_ACTION_DPAD_DOWN = 12,
    GAL_ACTION_DPAD_LEFT = 13,
    GAL_ACTION_DPAD_RIGHT = 14
} gal_action_t;

typedef enum gal_memory_pressure {
    GAL_MEM_PRESSURE_NORMAL = 0,
    GAL_MEM_PRESSURE_WARNING = 1,
    GAL_MEM_PRESSURE_CRITICAL = 2
} gal_memory_pressure_t;

typedef enum gal_log_level {
    GAL_LOG_DEBUG = 0,
    GAL_LOG_INFO = 1,
    GAL_LOG_WARN = 2,
    GAL_LOG_ERROR = 3
} gal_log_level_t;

typedef void (*gal_log_callback_t)(gal_log_level_t level, const char *core_id, const char *message, void *userdata);
typedef void (*gal_text_hook_callback_t)(const char *speaker, const char *utf8_text, void *userdata);
typedef void (*gal_audio_push_callback_t)(const float *interleaved_pcm, uint32_t frame_count, uint32_t sample_rate, uint32_t channels, void *userdata);
typedef void (*gal_save_notify_callback_t)(uint32_t slot, const char *save_path, void *userdata);

typedef struct gal_core_descriptor {
    const char *core_id;
    const char *display_name;
    const char *version;
    const char *license_spdx;
    gal_engine_id_t engine_id;
    gal_jit_backend_t supported_jit_backend;
    bool supports_savestates;
    bool supports_text_hook;
} gal_core_descriptor_t;

typedef struct gal_core_init_config {
    uint32_t abi_version;
    bool jit_available;
    bool jit_enabled;
    bool jit_ring_buffer_enabled;
    uint32_t jit_code_cache_limit_mb;
    bool txm_active;
    uint32_t texture_cache_limit_mb;
    uint32_t low_memory_evict_threshold_mb;
    const char *save_dir_path;
    const char *cache_dir_path;
    const char *font_dir_path;
    const char *default_encoding;
    void *native_metal_layer;
    gal_log_callback_t log_cb;
    gal_text_hook_callback_t text_hook_cb;
    gal_audio_push_callback_t audio_push_cb;
    gal_save_notify_callback_t save_notify_cb;
    void *host_userdata;
} gal_core_init_config_t;

typedef struct gal_game_launch_params {
    const char *game_root_path;
    const char *entry_file_path;
    const char *encoding_override;
    const char *custom_font_path;
    uint32_t viewport_width;
    uint32_t viewport_height;
    float viewport_scale;
} gal_game_launch_params_t;

typedef struct gal_input_event {
    gal_input_type_t type;
    gal_action_t action;
    float x;
    float y;
    uint32_t key_code;
    uint32_t pointer_id;
} gal_input_event_t;

typedef struct gal_video_surface {
    gal_surface_backend_t backend;
    gal_pixel_format_t pixel_format;
    uint32_t width;
    uint32_t height;
    uint32_t stride_bytes;
    const void *pixel_buffer;
    void *metal_texture_handle;
    bool frame_dirty;
} gal_video_surface_t;

typedef struct gal_core_handle gal_core_handle_t;

typedef struct gal_core_vtable {
    uint32_t abi_version;
    gal_core_descriptor_t descriptor;
    gal_result_t (*init)(const gal_core_init_config_t *config, void **out_core_ctx);
    gal_result_t (*load_game)(void *core_ctx, const gal_game_launch_params_t *params);
    gal_result_t (*frame_step)(void *core_ctx, double delta_seconds);
    gal_result_t (*send_input)(void *core_ctx, const gal_input_event_t *event);
    gal_result_t (*get_video_surface)(void *core_ctx, gal_video_surface_t *out_surface);
    uint32_t (*audio_callback)(void *core_ctx, float *out_interleaved_pcm, uint32_t frame_count, uint32_t sample_rate, uint32_t channels);
    gal_result_t (*save_state)(void *core_ctx, uint32_t slot, const char *state_path);
    gal_result_t (*load_state)(void *core_ctx, uint32_t slot, const char *state_path);
    void (*notify_memory_pressure)(void *core_ctx, gal_memory_pressure_t level);
    void (*notify_jit_state_changed)(void *core_ctx, bool jit_available, bool jit_enabled, uint32_t cache_limit_mb);
    void (*set_text_hook_enabled)(void *core_ctx, bool enabled);
    void (*set_encoding_override)(void *core_ctx, const char *encoding_name);
    const char *(*get_last_error)(void *core_ctx);
    void (*teardown)(void *core_ctx);
} gal_core_vtable_t;

/* Core Registry & Unified Lifecycle API */
GAL_API gal_result_t gal_core_register_vtable(const gal_core_vtable_t *vtable);
GAL_API const gal_core_descriptor_t *gal_core_find_descriptor(const char *core_id);
GAL_API size_t gal_core_list_descriptors(const gal_core_descriptor_t **out_list, size_t max_count);

GAL_API gal_result_t gal_core_init(const char *core_id, const gal_core_init_config_t *config, gal_core_handle_t **out_handle);
GAL_API gal_result_t gal_core_load_game(gal_core_handle_t *handle, const gal_game_launch_params_t *params);
GAL_API gal_result_t gal_core_frame_step(gal_core_handle_t *handle, double delta_seconds);
GAL_API gal_result_t gal_core_send_input(gal_core_handle_t *handle, const gal_input_event_t *event);
GAL_API gal_result_t gal_core_get_video_surface(gal_core_handle_t *handle, gal_video_surface_t *out_surface);
GAL_API uint32_t gal_core_audio_callback(gal_core_handle_t *handle, float *out_interleaved_pcm, uint32_t frame_count, uint32_t sample_rate, uint32_t channels);
GAL_API gal_result_t gal_core_save_state(gal_core_handle_t *handle, uint32_t slot, const char *state_path);
GAL_API gal_result_t gal_core_load_state(gal_core_handle_t *handle, uint32_t slot, const char *state_path);
GAL_API void gal_core_notify_memory_pressure(gal_core_handle_t *handle, gal_memory_pressure_t level);
GAL_API void gal_core_notify_jit_state_changed(gal_core_handle_t *handle, bool jit_available, bool jit_enabled, uint32_t cache_limit_mb);
GAL_API void gal_core_set_text_hook(gal_core_handle_t *handle, bool enabled);
GAL_API void gal_core_set_encoding_override(gal_core_handle_t *handle, const char *encoding_name);
GAL_API const char *gal_core_get_last_error(const gal_core_handle_t *handle);
GAL_API void gal_core_teardown(gal_core_handle_t **handle);

#ifdef __cplusplus
}
#endif

#endif /* GAL_CORE_ABI_H */
