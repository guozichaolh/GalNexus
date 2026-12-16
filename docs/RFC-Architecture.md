# GalNexus 技术架构规格书（RFC-Architecture · 已合并 ECR-01）

- **状态：** Phase 1（含 ECR-01 轻量化地基）已实现并提交评审；Phase 2–8 按路线图严格顺序推进
- **目标平台：** iOS 16.0+ (`arm64` 真机未签名 `.ipa` + Apple Silicon `iphonesimulator` CI 单元测试)
- **宿主工程：** XcodeGen (`project.yml`) + SwiftUI / UIKit + 纯 C99 `GalCoreABI`
- **变更单合并：** 本文档已正式吸收 **ECR-01**（JIT-First 满血优先策略、Tier 1/2/3 三级去系统兼容架构、全阶段 4GB RAM 防 Jetsam 5 大硬红线与分级 Entitlements）。

---

## 一、总体架构与核心隔离设计（RetroArch-Style Core Isolation）

GalNexus 采用与 RetroArch 类似但针对 iOS 静态链接与沙盒约束深度改造的**分层隔离架构**：

```mermaid
flowchart TD
    UI["SwiftUI / UIKit 宿主壳 (GameLibrary / ImportHub / JITControlCenter / PlayerHUD)"]
    Bridge["Swift CoreBridge (GalCoreBridge / GalJITManager / EncodingService / MemoryBudgetManager)"]
    Web["阵营 A 运行时 (LocalGameHTTPServer + WebSavePersistenceStore + WebBridgeScriptFactory + WKWebView)"]
    ABI["GalCoreABI (纯 C99 统一桥接 + 核心注册表 + JITProbe + MemoryMonitor + Archive + Encoding)"]
    Shared["GalSharedDeps.xcframework (zlib, zstd, xz, libarchive, uchardet; Phase 2+ 扩展 SDL2, ANGLE, FFmpeg, WAMR, LuaJIT 等)"]
    Cores["阵营 B–E 独立引擎核心 .xcframework (-fvisibility=hidden，仅导出唯一 gal_core_get_vtable_<id> 符号)"]

    UI --> Bridge
    UI --> Web
    Bridge --> ABI
    Web --> Bridge
    ABI --> Shared
    Cores --> ABI
    Cores --> Shared
```

### 1.1 五大工程边界约束
1. **Zero-Stub Rule（零残缺桩铁律）：** 绝不用 Swift/JS 从零拼凑残缺的 KiriKiri/ONScripter/Ren'Py/商业引擎解释器；所有原生引擎必须基于经验证的上游 C/C++/Rust 核心，所有 Phase 1 已交付模块均完整实现业务闭环。
2. **符号彻底隔离：** 所有底层依赖与引擎核心编译时均强制开启 `-fvisibility=hidden`（与 `-fvisibility-inlines-hidden`）。每个引擎核心仅暴露一个唯一命名的工厂入口 `gal_core_get_vtable_<engine_id>(void)`；其余内部符号全部隐藏，CI 阶段通过 `nm -gU` 自动校验，彻底杜绝 iOS 静态链接多核心时的重复符号冲突。
3. **公共底座集中单份链接：** 公共第三方库统一集中交叉编译为 `GalSharedDeps.xcframework`（Phase 1 包含 `zlib`、`zstd`、`xz`、`libarchive`、`uchardet`；Phase 2 起扩充 `SDL2`、`ANGLE`、`FFmpeg`、`WAMR`、`LuaJIT`、`FreeType`、`libpng`、`libjpeg-turbo`、`libwebp`、`libogg`、`libvorbis`、`opus`、`OpenSSL`、`ICU`），所有引擎核心共享同一版本头文件与静态产物，严禁各自私自捆绑重复副本。
4. **工程全声明式生成：** 严禁提交或手改 `.pbxproj`，统一通过 `project.yml`（XcodeGen）生成 `.xcodeproj`。
5. **依赖与主程序分离构建：** `build-deps.yml` 预编译外部 C/C++/Rust 依赖与 `GalCoreABI` 为 `.xcframework` 并缓存/发布；`build-ipa.yml` 拉取预编译包完成主 App 编译、单元测试与未签名 `.ipa` 打包，主构建控制在 5 分钟以内。

---

## 二、全量 5 大阵营 / 近 20 款引擎与依赖选型清单

> 所有 URL、Commit/Tag 及协议均于 2026-12-16 通过 GitHub API 实测核验，并集中锁定于 [`deps/deps-manifest.json`](../deps/deps-manifest.json)。

### 2.1 公共底层依赖矩阵

| 依赖库 | 上游仓库 URL | 锁定 Tag / Commit | 开源协议 (SPDX) | 引入阶段 | 关键裁剪与 iOS 编译策略 |
| --- | --- | --- | --- | --- | --- |
| `zlib` | `https://github.com/madler/zlib.git` | `v1.3.2` | `Zlib` | Phase 1 | 仅编静态库 `libz.a`，禁用测试与共享库 |
| `zstd` | `https://github.com/meta/zstd.git` | `v1.6.0` | `BSD-3-Clause OR GPL-2.0-only` | Phase 1 | 从 `build/cmake` 构建静态库，开启 `ZSTD_LEGACY_SUPPORT` |
| `xz` (`liblzma`) | `https://github.com/tukaani-project/xz.git` | `v5.8.5` | `0BSD` | Phase 1 | 仅编 `liblzma.a`，关闭 CLI 工具与文档 |
| `libarchive` | `https://github.com/libarchive/libarchive.git` | `v3.8.11` | `BSD-2-Clause` | Phase 1 | 静态库 `archive_static`，强制 `-DHAVE_FORK=0 -DHAVE_VFORK=0 -DHAVE_POSIX_SPAWNP=0 -DHAVE_POSIX_SPAWN=0` 适配 iOS 沙盒 |
| `uchardet` | `https://github.com/BYVoid/uchardet.git` | `4e685757780c` | `MPL-1.1 OR GPL-2.0-or-later OR LGPL-2.1-or-later` | Phase 1 | 仅编 `--target libuchardet`（C++ 静态库，App 链接 `libc++.tbd`），跳过跨编译测试可执行文件 |
| `SDL2` | `https://github.com/libsdl-org/SDL.git` | `release-2.32.10` | `Zlib` | Phase 2 | Metal 渲染 + CoreAudio + UIKit 触控后端 |
| `ANGLE` | `https://github.com/google/angle.git` (备选 `kakashidinho/metalangle.git`) | `17d7819745fb` (`ec925142edeb`) | `BSD-3-Clause` | Phase 2 | OpenGL ES 2.0/3.0 → Metal 转译层 |
| `FFmpeg` | `https://github.com/FFmpeg/FFmpeg.git` | `release/7.1` (`f1a02c16cb0f`) | `LGPL-2.1-or-later` | Phase 2 | **严格 `--disable-gpl --disable-nonfree`**，裁剪至 MPEG-1/2、WMV/VC-1、VP8/9、Theora、H.264/HEVC、Vorbis、Opus、ADPCM、WMA |
| `WAMR` | `https://github.com/wasm-micro-runtime/wasm-micro-runtime.git` | `WAMR-2.4.6` | `Apache-2.0 WITH LLVM-exception` | Phase 2 | 默认解释器；有 JIT 且开启时切换 Fast-JIT |
| `LuaJIT` | `https://github.com/LuaJIT/LuaJIT.git` | `v2.1` (`b82d612fe6d4`) | `MIT` | Phase 2 | ARM64 build；无 JIT 调用 `LUAJIT_MODE_OFF` 走高速 ASM 解释器，有 JIT 动态切 `ON` |
| `FreeType` | `https://github.com/freetype/freetype.git` | `VER-2-14-3` | `FTL OR GPL-2.0-or-later` | Phase 2 | 矢量字形光栅化 |
| `libpng` | `https://github.com/pnggroup/libpng.git` | `v1.6.59` | `libpng-2.0` | Phase 2 | ARM64 NEON 优化 |
| `libjpeg-turbo` | `https://github.com/libjpeg-turbo/libjpeg-turbo.git` | `3.2.1` | `IJG AND BSD-3-Clause AND Zlib` | Phase 2 | ARM64 SIMD JPEG 解码 |
| `libwebp` | `https://github.com/webmproject/libwebp.git` | `v1.6.0` | `BSD-3-Clause` | Phase 2 | WebP 静/动图解码 |
| `ogg/vorbis/opus` | `xiph/ogg`, `xiph/vorbis`, `xiph/opus` | `v1.3.6` / `v1.3.7` / `v1.6.1` | `BSD-3-Clause` | Phase 2 | 全能音频底层解码 |
| `OpenSSL` | `https://github.com/openssl/openssl.git` | `openssl-3.5.10` | `Apache-2.0` | Phase 4 | CPython / Ruby 加密与网络层依赖 |
| `ICU` | `https://github.com/unicode-org/icu.git` | `release-79.1` | `Unicode-3.0` | Phase 5 | `EasyRPG/liblcf` 与 `mkxp-z` CJK 编码与正则依赖 |

### 2.2 五大阵营引擎核心选型矩阵

| 阵营 | 引擎 / 家族 | 拟选上游仓库 URL | 锁定版本 / Commit | 开源协议 | 阶段 | 核心依赖树 |
| --- | --- | --- | --- | --- | --- | --- |
| **A** | TyranoScript / TyranoBuilder | `https://github.com/ShikemokuMK/tyranoscript.git`（参考规范；运行时来自用户游戏目录） | `v514` (`4868f30bca2d`) | `MIT` | Phase 1 | `LocalGameHTTPServer` + `WKWebView` + `WebSavePersistenceStore` |
| **A** | RPG Maker MV / MZ | 游戏内嵌 `js/rpg_core.js` / `js/rmmz_core.js` | Game-Bundled | 商业随包 | Phase 1 | 同上 + 虚拟方向键 / IndexedDB 镜像 |
| **A** | WebGAL / Monogatari / Twine / Light.vn(Web) / Construct | `OpenWebGAL/WebGAL` (`29459a7dee46`), `Monogatari/Monogatari` (`v2.10.0`), `klembot/twinejs` (`2.12.1`) | 已锁定 | `MPL-2.0` / `MIT` / `GPL-3.0`(仅数据) | Phase 1 | 仅通过本地 HTTP 托管用户导出目录，不静态链接前端脚本 |
| **B** | ONScripter 全家族 (Yuri / Jh / EN / RU / Ponscripter) | 主核心 `https://github.com/YuriSizuku/OnscripterYuri.git`；家族补充 `ONScripter-Jh` (`v0.8.0`), `Galladite27/ONScripter-EN`, `umineko-project/onscripter-ru` (`360b733cfb36`), `07th-mod/ponscripter-fork` (`ba457e4261f9`) | `c8d053c1af1e` | `GPL-2.0-only` | Phase 2 | `SDL2`, `FreeType`, `FFmpeg`, `LuaJIT`(NSLua), `libpng/jpeg/webp`, `ogg/vorbis` |
| **B** | VNDS | `https://github.com/chaoskagami/vndc.git` | `stable-2` (`5684d3f74986`) | `MIT` | Phase 2 | `SDL2`, `FreeType`, `libpng/jpeg`, `ogg/vorbis` |
| **B** | KiriKiri2 / KiriKiriZ | `https://github.com/krkrsdl2/krkrsdl2.git`（AlphaMovie 参考 `xmoezzz/AlphaMovieDecoder`） | `16a55558a7ef` | `MIT` | Phase 3 | `SDL2`, `ANGLE`, `FFmpeg`, `WAMR`, `FreeType`, `libpng/jpeg/webp`, `ogg/vorbis/opus`, `zlib` |
| **B** | Ren'Py 8 (+ 6/7 兼容层) | `https://github.com/renpy/renpy.git` + `https://github.com/renpy/renpy-build.git` + `python/cpython` | `4475a8469a67` / `renpy-8.6.2.26112614` | `MIT` / `PSF-2.0` | Phase 4 | `SDL2`, `ANGLE`, `FFmpeg`, `FreeType`, `OpenSSL`, `libpng/jpeg/webp`, `zlib` |
| **C** | RealLive | `https://github.com/eglaysher/rlvm.git` | `e38cda7783dc` | `GPL-3.0-or-later` | Phase 5 | `SDL2`, `ANGLE`, `FreeType`, `ogg/vorbis`, `zlib` |
| **C** | AVG32 | `https://github.com/xmoezzz/siglus_rs.git`（AVG32 Rust 模块，主选）；参考 `weimingtom/xkanon_fork` | `main` | `MPL-2.0` (`GPL-2.0` 备选) | Phase 5 | `SDL2`, `FreeType`, `FFmpeg` |
| **C** | AliceSoft System 3.x / 4.x | `https://github.com/nunuhara/xsystem35-sdl2.git` & `https://github.com/nunuhara/xsystem4.git` | `1cd949f597c0` / `5977ad9ddef2` | `GPL-2.0-or-later` | Phase 5 | `SDL2`, `ANGLE`, `FreeType`, `FFmpeg`, `ogg/vorbis`, `zlib` |
| **D** | RPG Maker 2000 / 2003 | `https://github.com/EasyRPG/Player.git` + `https://github.com/EasyRPG/liblcf.git` | `0.8.1.1` (`79bf7b00b9a7`) / `0.8.1` (`98460e4ff509`) | `GPL-3.0-or-later` + `MIT` | Phase 5 | `SDL2`, `ICU`, `FreeType`, `libpng`, `ogg/vorbis/opus`, `zlib/zstd` |
| **D** | RPG Maker XP / VX / VX Ace | `https://github.com/mkxp-z/mkxp-z.git` + `ruby/ruby` | `v2.4.2` (`a8f9d9ee3310`) | `GPL-2.0-or-later` + `Ruby/BSD-2-Clause` | Phase 5 | `SDL2`, `ANGLE`, `Ruby MRI (+YJIT)`, `OpenSSL`, `ICU`, `FreeType`, `ogg/vorbis` |
| **E** | Artemis Engine | `https://github.com/OWCramer/ArtemisKit.git`（审计候选 `SIRENA-Core/NextScene`） | `0.1.3` (`2c626b385b84`) | `MPL-2.0` | Phase 6 | `LuaJIT`, Metal 渲染, `FFmpeg` |
| **E** | CatSystem2 | `https://github.com/Enginehost-project/enginehost-catsystem2-plugin.git` | `2056e4c6c09c` | `GPL-3.0-or-later` | Phase 6 | **需 Phase 6 完整度审计**（确认渲染/音频闭环后接入） |
| **E** | BGI / Ethornell | `https://github.com/xmoezzz/ethornell-rs.git`（备选 `Cytlan/openbgi` `e6e9e24790d7`） | `3ec7ebc4857d` | `MPL-2.0` (`GPL-2.0` 备选) | Phase 6 | **需 Phase 6 完整度审计**，Rust `staticlib` C-ABI 封装 |
| **E** | SiglusEngine | `https://github.com/xmoezzz/siglus_rs.git` | `main` | `MPL-2.0` | Phase 6 | **需 Phase 6 完整度审计**，Rust `staticlib` + `FFmpeg` |
| **E** | YU-RIS | 暂无实测渲染/音频完备的开源玩家；解包/反编译参考 `ZQF-ReVN/RxYuris` 与 `shimamura-sakura/yuri` | 待审计 | `TBD` | Phase 6 | **严禁占位**：Phase 6 前置审计确认社区运行时或完整规范再立项 |
| **Tier 2** | `GalWin32Core` (去系统 Win32) | `ptitSeb/box64`, `ptitSeb/box86`, `jart/blink`（备选参考 `FEX-Emu/FEX`, `wine-mirror/wine`, `qemu/qemu`） | `v0.4.4` / `v0.3.8` / `1.1.0` | `MIT` / `ISC` / `LGPL-2.1` (`QEMU` 需 GPL-2.0 隔离) | **Phase 7** | x86/x86_64 → ARM64 JIT + 精简 Win32 HLE (`ANGLE/Metal`, `dsound/winmm`)；**Phase 1–6 全绿前禁止拉取代码** |
| **Tier 3** | `GalDroidCore` (去系统 Android) | `twoyi/twoyi` (AOT 底座参考), `KhronosGroup/MoltenVK`, `azahar-emu/dynarmic`（参考 `android_translation_layer`） | `0.5.4` / `v1.4.2` / `a46601580d55` | `MPL-2.0` / `Apache-2.0` / `0BSD` (`ATL` 需 GPL-3.0 隔离) | **Phase 8** | 用户态 `arm64-v8a` XNU syscall 直通 + DEX AOT/JIT + ANGLE/MoltenVK + `dynarmic` ARM32 JIT；**Phase 1–6 全绿前禁止拉取代码** |

---

## 三、开源协议兼容性矩阵与隔离方案（GPL / LGPL / MPL / MIT 混合链接合规）

在 iOS 上由于所有静态库最终打入同一 Mach-O 可执行文件，必须精确管理 **GPL-2.0-only**、**GPL-3.0-or-later**、**MPL-2.0**、**LGPL-2.1** 与 **MIT/BSD/Apache-2.0** 之间的传染边界：

1. **为什么阵营 A（Phase 1）无任何 GPL 污染？**
   - 宿主 Swift 代码、`GalCoreABI`（MIT）、`zlib`（Zlib）、`zstd`（启用 `BSD-3-Clause` 分支）、`xz`（0BSD）、`libarchive`（BSD-2-Clause）、`uchardet`（启用 `MPL-1.1 / LGPL-2.1` 分支）均非强传染 GPL。
   - 用户自行导入的 WebGAL（MPL-2.0）、Twine（GPL-3.0 导出网页）或商业 RPG Maker MV/MZ HTML5 包通过 `127.0.0.1` HTTP 在独立进程 `WebContent` (`WKWebView`) 中运行，与宿主之间是标准文档数据通信，不发生源码或二进制静态链接。
2. **GPL-2.0-only 与 GPL-3.0 / Apache-2.0 的冲突本质：**
   - **冲突 1：** `GPL-2.0-only`（如 `OnscripterYuri`、`ONScripter-Jh`、`ponscripter-fork`）与 `GPL-3.0`（如 `rlvm`、`EasyRPG Player`、`enginehost-catsystem2-plugin`）以及 `Apache-2.0`（如 `WAMR`、`OpenSSL 3.x`）在**同一进程静态链接**时许可证互不兼容。
   - **冲突 2：** `FFmpeg` 若开启 `--enable-gpl` 会传染整个宿主；同时 `FFmpeg` 的 `LGPL-2.1` 要求静态链接时必须向用户提供可重链接的 `.o`/`.a` 中间产物及源码（GitHub Actions 产出并保留 `GalSharedDeps.xcframework` + `deps-manifest.json` 即可满足分发合规）。
3. **GalNexus 双构建 Profile + 动态 `.framework` 隔离方案（含 Phase 7/8 协议审计）：**
   - **`GalNexus-Permissive`（MIT / MPL-2.0 / BSD / LGPL 兼容档，默认构型）：**
     - 允许直接静态链接：MIT/BSD/Apache-2.0/MPL-2.0/LGPL-2.1 核心（`krkrsdl2`, `vndc`, `Ren'Py`, `WAMR`, `LuaJIT`, `FFmpeg --disable-gpl`, `siglus_rs`, `ethornell-rs`, `ArtemisKit`，以及 Phase 7 `box64/box86/blink` [MIT/ISC]、Phase 8 `twoyi/MoltenVK/dynarmic` [MPL-2.0/Apache-2.0/0BSD]）。
     - 通过 `xcodebuild` **Embedded Dynamic Framework (`Frameworks/*.framework` + `dlopen()`)** 或**独立 App Profile** 隔离所有 GPL 核心，避免不同许可证静态合并冲突。
   - **`GalNexus-Full-GPLv3`（社区自编译全量整合档）：**
     - 统一以 **GPL-3.0-or-later** 发布整包，兼容 `GPL-2.0-or-later` 核心（`xsystem35-sdl2`, `xsystem4`, `mkxp-z`, `onscripter-ru`）、`GPL-3.0` 核心（`rlvm`, `EasyRPG Player`, `android_translation_layer`）与 `Apache-2.0`（`WAMR`, `OpenSSL 3.5`, `MoltenVK`）。
     - 严格 `GPL-2.0-only` 核心（`OnscripterYuri` / `ONScripter-Jh` / 若选用 `QEMU TCG`）**禁止与 Apache-2.0 / GPL-3.0 静态混编**，在全量包中作为独立编译开关或动态插件模块隔离；且每个仓库在链接前均于 `GalCoreDescriptor.license_spdx` 中显式声明。

---

## 四、`GalCoreABI` 完整纯 C99 接口设计

全部公开接口位于 [`CoreABI/include/gal_core_abi.h`](../CoreABI/include/gal_core_abi.h)，编译期启用 `-std=c99 -fvisibility=hidden`：

```c
#define GAL_CORE_ABI_VERSION 0x00010000u

typedef struct gal_core_init_config {
    uint32_t abi_version;
    bool jit_available;                  /* 运行期探测结果：系统允许 JIT */
    bool jit_enabled;                    /* JIT-First 生效开关（有 JIT 自动满血启用） */
    bool jit_ring_buffer_enabled;        /* 启用 4GB 机型固定环形代码缓存覆写策略 */
    uint32_t jit_code_cache_limit_mb;    /* 4GB 机型 32~48MB 环形上限，大内存 64~128MB */
    bool txm_active;                     /* 是否处于 TXM 硬件约束设备 */
    uint32_t texture_cache_limit_mb;     /* CG 纹理缓存硬上限（4GB 机型 <= 500MB） */
    uint32_t low_memory_evict_threshold_mb; /* 动态驱逐水位红线，默认 250MB */
    const char *save_dir_path;
    const char *cache_dir_path;
    const char *font_dir_path;
    const char *default_encoding;
    void *native_metal_layer;            /* CAMetalLayer*，供原生/ANGLE 渲染 */
    gal_log_callback_t log_cb;
    gal_text_hook_callback_t text_hook_cb;
    gal_audio_push_callback_t audio_push_cb;
    gal_save_notify_callback_t save_notify_cb;
    void *host_userdata;
} gal_core_init_config_t;
```

### 核心生命周期函数表（`gal_core_vtable_t` 与 `GAL_API` 分发函数）
- `gal_core_register_vtable(const gal_core_vtable_t *vtable)`：注册核心虚表（含 `abi_version` 校验）。
- `gal_core_init(const char *core_id, const gal_core_init_config_t *config, gal_core_handle_t **out_handle)`：创建核心实例并校验/下发 JIT 与内存配额。
- `gal_core_load_game(gal_core_handle_t *handle, const gal_game_launch_params_t *params)`：挂载游戏根目录（支持安全作用域路径与存档隔离路径）。
- `gal_core_frame_step(gal_core_handle_t *handle, double delta_seconds)`：驱动单帧逻辑与渲染。
- `gal_core_send_input(gal_core_handle_t *handle, const gal_input_event_t *event)`：统一传递触控指针、手势动作（`CONFIRM/CANCEL/BACKLOG/SKIP_HOLD/AUTO_TOGGLE/HIDE_UI/FORCE_SKIP_VIDEO`）与虚拟按键。
- `gal_core_get_video_surface(gal_core_handle_t *handle, gal_video_surface_t *out_surface)`：获取当前输出表面描述符（Metal 纹理 / RGBA8888 帧缓冲）。
- `gal_core_audio_callback(gal_core_handle_t *handle, float *out_interleaved_pcm, uint32_t frame_count, uint32_t sample_rate, uint32_t channels)`：CoreAudio 拉取回调。
- `gal_core_save_state(gal_core_handle_t *handle, uint32_t slot, const char *path)` / `gal_core_load_state(...)`：统一即时存档/读档。
- `gal_core_notify_memory_pressure(gal_core_handle_t *handle, gal_memory_pressure_t level)` & `gal_core_notify_jit_state_changed(...)`：响应 Jetsam 低内存驱逐纹理缓存及前后台切换 JIT 状态变更。
- `gal_core_teardown(gal_core_handle_t **handle)`：销毁核心实例、回收全局/静态状态并置空句柄，保证连续切换多款游戏后内存回归基线。

---

## 五、`GalJITManager` JIT-First 满血优先与无感兜底架构（含 TXM 兼容）

> **[ECR-01 覆写]** 废除旧版“保守可选/弹窗等待”策略，改为 **JIT-First 满血优先 + 静默无感免 JIT 兜底**：默认以 JIT 开启作为第一性能主路径；未挂载 JIT 时不弹窗阻断、不闪退，无缝回退至 AOT / 高速解释器路径，仅以极简角落徽章（`⚡ JIT` / `标准`）区分。

### 5.1 安全探测流程（零盲写、零 `SIGBUS`）
实现位于 [`CoreABI/src/gal_jit_probe.c`](../CoreABI/src/gal_jit_probe.c) 与 [`Sources/GalNexus/CoreBridge/GalJITManager.swift`](../Sources/GalNexus/CoreBridge/GalJITManager.swift)：

1. **内核签名标志检查：** 调用 `csops(getpid(), CS_OPS_STATUS, &flags, sizeof(flags))` 检查 `CS_DEBUGGED (0x10000000)`；同时通过 `sysctl(CTL_KERN, KERN_PROC, KERN_PROC_PID)` 读取 `kp_proc.p_flag & P_TRACED` 辅助诊断调试器是否仍挂载。
2. **TXM (Trusted Execution Monitor) 探测：** 以纯只读方式扫描 `/private/preboot/<96-hex-uuid>/usr/standalone/firmware/FUD/Ap,TrustedExecutionMonitor.img4` 是否存在。
   - **绝对安全原则：** 探测期间**严禁**执行 `mmap(..., PROT_EXEC | MAP_JIT)` 后直接写入机器码测试，防止在未挂载 JIT 或 TXM 未完成握手时触发 `SIGBUS` / `EXC_BAD_ACCESS` 闪退。
3. **W^X 支持探测：** 通过 `dlsym(RTLD_DEFAULT, "pthread_jit_write_protect_supported_np")` 检查硬件 W^X 写保护切换 API 可用性。
4. **JIT-First 判定与静默回退策略：**
   - **已探测到 `CS_DEBUGGED`（默认满血主路径）：** 非 TXM 设备直接 `jit_available_direct = true`；TXM 设备标记 `txm_handshake_required = true`，通过 StikDebug TXM 协议授权 RX 页后以 `pthread_jit_write_protect_np` 切换 W^X，全速激活各层 JIT（LuaJIT Trace、Ruby YJIT、CPython 3.13+ JIT、WAMR Fast-JIT 及后续 x86 / ARM32 / DEX JIT），顶部/HUD 角落显示 `⚡ JIT`。
   - **未探测到 `CS_DEBUGGED`（无感兜底路径）：** `jit_available = false`，角标静默显示 `标准`，所有引擎自动切换 AOT 预编译 / 高速 ASM 解释器路径启动，**严禁弹窗阻断或闪退**。
5. **前后台切换失效重探：** SwiftUI `scenePhase == .active` 时触发 `GalJITManager.refreshStatus(reason: .foregroundBecameActive)`，一旦发现 `CS_DEBUGGED` 失效，立即通过 `gal_core_notify_jit_state_changed` 静默切回解释器兜底，仅更新内部状态与角标。

### 5.2 分引擎精准配额与 4GB RAM 环形 JIT 缓存上限
通过 `gal_memory_get_snapshot()` 读取 `hw.memsize` 与 `os_proc_available_memory()`：
- **4GB RAM 机型（`<= 4.5 GiB`）：** 所有 JIT 可执行代码缓存锁死在 **32 MB（推荐） / 48 MB（硬上限）固定环形缓冲区（Ring Buffer）**，写满自动覆写冷块防止挤占纹理内存；CG 纹理缓存上限 **384 MB / 500 MB**。
- **6GB RAM 机型：** JIT **64 MB / 96 MB**；纹理 **640 MB / 768 MB**。
- **8GB+ RAM 机型：** JIT **128 MB / 128 MB**；纹理 **1024 MB / 1280 MB**。
- **分引擎 JIT-First 策略：**
  - **Camp A (Web):** 原生直接使用 `WKWebView` 系统内置 JS JIT，绝不编写额外绕过代码。
  - **Lua (ONScripter NSLua / Artemis):** 有 JIT 自动全速启用 LuaJIT Trace (`LUAJIT_MODE_ON`)；无 JIT 时切 `LUAJIT_MODE_OFF` 走高速 ASM 解释器。
  - **Ruby (`mkxp-z`):** 有 JIT 自动激活 YJIT；无 JIT 时无感回退标准 Ruby MRI 解释器。
  - **Python (Ren'Py 8):** 有 JIT 时激活 CPython 3.13+ Copy-and-Patch JIT；无 JIT 时回退标准 CPython。
  - **WASM 沙盒 (WAMR):** 有 JIT 自动切换 Fast-JIT；无 JIT 时回退解释器。
  - **Tier 2 (`GalWin32Core`) & Tier 3 (`GalDroidCore`):** 有 JIT 分别启用 x86/x86_64→ARM64、ART/DEX JIT 与 ARM32→ARM64 (`dynarmic`)；无 JIT 回退解释器 / 导入期 AOT 预编译。

---

## 五（附）、全局 4GB RAM 防 Jetsam 红线与三级去系统兼容架构（ECR-01 新增）

### A.1 三级去系统兼容架构（严禁内置完整 Windows / Android / LineageOS 镜像）

```mermaid
flowchart LR
    Import["导入 .apk / .xapk / .exe / 目录"] --> Sniff["EngineDetector 流式探测"]
    Sniff -->|"Tier 1: APK/XAPK 含 Krkr/Ren'Py/ONS/Tyrano/RMMV/WebGAL"| T1["Tier 1 资源劫持 → 直送原生 iOS 核心"]
    Sniff -->|"Tier 2: 闭源 2D/轻 3D PC .exe / .dll"| T2["Tier 2 (Phase 7) GalWin32Core: Box86/64/Blink + Win32 HLE"]
    Sniff -->|"Tier 3: 真·安卓独占 APK (Unity/Godot/Java)"| T3["Tier 3 (Phase 8) GalDroidCore: Twoyi AOT + Husk arm64 + dynarmic"]
```

1. **Tier 1（Phase 1–6 原生核心 + APK/XAPK 智能拆包劫持）：**
   - 导入 `.apk` / `.xapk` 时，通过 `gal_archive_list_entries()` 流式只读扫描 ZIP 目录头（`assets/` 与 `lib/`），零整包解压即可识别套壳引擎：
     - 命中 `assets/www/js/rmmz_core.js` / `rpg_core.js`、`tyrano/`、`game/config.txt` → Phase 1 即刻劫持剥离交由 `WKWebView` 满帧运行；
     - 命中 `*.xp3` / `libkrkr*.so`、`assets/renpy/` / `librenpython.so`、`arc.nsa` / `0.txt` / `libonscripter*.so`、`*.pfs` / `libartemis*.so`、`libeasyrpg*.so` → Phase 2–6 劫持交由对应原生 iOS 核心运行，**绝不启动任何安卓兼容层**。
2. **Tier 2（新 Phase 7 — 无系统 Windows 兼容层 `GalWin32Core`）：**
   - 借鉴轻量化 PC 兼容思路，专攻闭源 2D/轻 3D PC 独占作，并复用为 KiriKiri 等引擎闭源 `.dll` 插件执行器。
   - 转译主路径优先基于 `MIT` / `ISC` 的 `ptitSeb/box86`、`ptitSeb/box64` 与 `jart/blink`（`QEMU TCG` 仅作 GPL-2.0 隔离备选）实现 x86/x86_64 → ARM64 JIT 动态重编译（无 JIT 时回退解释模式）。
   - 搭配精简原生 Win32 HLE 垫片：`kernel32`、`user32`、`advapi32`、`gdi32`、`ddraw`、`d3d8/9 → ANGLE/Metal`、`dsound`/`winmm`、内置 Shift-JIS/GBK 代码页转区模拟及音视频媒体 API 截获。
3. **Tier 3（新 Phase 8 — 轻量化用户态 Android 兼容层 `GalDroidCore`）：**
   - 融合 **Twoyi 极速 AOT 底座 + JIT 满血加速 + Husk 用户态直通** 路线，专攻 Unity (`libil2cpp.so`) / Godot / 原生 Java 等真·安卓独占 APK。无 Linux 内核、无桌面、无 GMS。
   - **64 位 `.so` (`arm64-v8a`) 零 CPU 转译：** 直接加载 ELF 至用户态地址空间，通过修补/PLT Hook 拦截 Bionic Linux syscall（`openat`, `mmap`, `futex`, `clock_gettime` 等）转发至 Darwin/XNU。
   - **DEX 字节码 AOT + JIT 双级加速：** 导入期进行轻量 AOT 预编译保证无 JIT 亦流畅；有 JIT 时叠加 ART/DEX 运行时 JIT。
   - **图形与 32 位兼容：** OpenGL ES / Vulkan 经 ANGLE / MoltenVK (`Apache-2.0`) 直通 Metal；仅在 32 位独占 (`armeabi-v7a`) 老包且处于 JIT 主路径时启用 `dynarmic` (`0BSD`) ARM32 → ARM64 动态重编译。

### A.2 全局 4GB RAM 防 Jetsam 五项硬红线（普通侧载红线 ~1.8GB–2.1GB）
1. **只读资源强制 Clean `mmap`：** 通过 [`CoreABI/include/gal_mmap.h`](../CoreABI/include/gal_mmap.h) 与 [`Sources/GalNexus/Storage/CleanMappedFile.swift`](../Sources/GalNexus/Storage/CleanMappedFile.swift) 对大封包（`.xp3/.rpa/.pfs/.apk/.obb`）、音频流与只读代码段一律采用 `mmap(PROT_READ, MAP_PRIVATE)` + 立即关闭 `fd`，不计入 `phys_footprint` 脏页内存且内核可随时回收洁净页。
2. **实时硬件 ASTC 纹理压缩（Phase 2+ 渲染底座）：** 在 Metal / ANGLE 渲染层对高频静态背景与大分辨率立绘异步压为 ASTC 4x4/6x6（显存立降 75%–85%），4GB 机型默认对超过 `2048px` 的纹理自动降采样。
3. **三层互斥内存竞技场（Exclusive Memory Arena）：** `MemoryBudgetManager` 维护 `tier1NativeOrWeb` / `tier2Win32` / `tier3Android` 互斥状态机，严禁多子系统同时驻留；退出或切换游戏时触发 `munmap` + `madvise(MADV_FREE)` + `gal_core_teardown()`，确保 1 秒内将物理内存打回基线（`< 80 MB`）。
4. **JIT 代码缓存固定环形上限：** 4GB 机型所有 JIT 代码缓存严格锁死于 **32 MB–48 MB 固定环形缓冲区（Ring Buffer）**，写满自动覆写冷块。
5. **250 MB 激进驱逐水位与分级 Entitlements：** 轮询 `os_proc_available_memory()`，当可用余量 `< 250 MB` 时立即发出 `GAL_MEM_PRESSURE_CRITICAL` 激进驱逐非活跃 LRU 纹理缓存；`project.yml` 提供 `Release`（`GalNexus-FreeSideload.entitlements`，自动剥离 `increased-memory-limit` 防免费自签安装失败）与 `Release-HighMemory`（`GalNexus-PaidSign.entitlements`，启用 `com.apple.developer.kernel.increased-memory-limit`）。

---

## 六、渲染、音视频、编码字体与交互架构

1. **统一 Metal / ANGLE 底座（Phase 2–6）：** 所有原生渲染走 Metal，OpenGL ES 引擎统一通过 ANGLE Metal 后端转译；Alpha 通道视频（如 `AlphaMovie` / `.amv` / `.omv`）由裁剪 LGPL FFmpeg 解码后在 Metal Fragment Shader 中实时合成遮罩通道。
2. **后台异步解码与 Jetsam 保护：** 图像解码置于并发后台队列；收到 `UIApplication.didReceiveMemoryWarningNotification` 时立即向 `MemoryBudgetManager` 和活跃核心发送 `GAL_MEM_PRESSURE_CRITICAL` 驱逐非当前画面 CG。
3. **编码探测与 Windows 字体映射：** `gal_encoding_detect()` 结合 BOM、严格 UTF-8 校验、`uchardet` 与日/中文双字节启发式评分（精准区分 `Shift-JIS/CP932`、`GB18030`、`Big5`、`EUC-JP`）；支持用户导入自定义 `.ttf/.otf/.ttc` 并通过映射表将 `MS Gothic` / `SimHei` / `SimSun` 等映射到实际字体，Web 运行时自动注入 `@font-face` CSS。
4. **零拷贝导包与触屏手势：**
   - 支持 iOS 文件 App 安全作用域书签（`bookmarkData(options: [])` + `startAccessingSecurityScopedResource()`）原地挂载，不占双倍存储。
   - 支持 `libarchive` 流式解压 `.zip/.rar/.7z`（自动通过 `EncodingService` 修复 Shift-JIS/GBK 压缩包文件名乱码）及内置 Wi-Fi Web + WebDAV 传包。
   - 统一触屏手势：单指=左键/确认，双指轻点=右键/菜单，双指下滑=履历 Backlog，长按=快进 Skip，三指=隐藏对话框截图，配合可折叠悬浮快捷栏与 RPG 虚拟按键板。

---

## 七、双流水线 CI 与缓存传递设计（< 5 分钟主构建）

1. **[`.github/workflows/build-deps.yml`](../.github/workflows/build-deps.yml)**（运行于 `macos-15`）：
   - 对 `deps/deps-manifest.json`、`CoreABI/**`、`Scripts/build-deps-ios.sh` 计算 `DEPS_HASH`。
   - 为 `iphoneos (arm64)` 与 `iphonesimulator (arm64)` 双架构编译 `zlib`、`zstd`、`xz`、`libarchive`、`uchardet`、`GalCoreABI`，校验 `nm -gU libGalCoreABI.a` 仅导出 `_gal_*` 符号后打包 `GalCoreABI.xcframework` 与 `GalSharedDeps.xcframework`。
   - 缓存至 `actions/cache@v4` (`galnexus-deps-ios-arm64-${DEPS_HASH}`) 并发布至滚动 Release `deps-prebuilt-v1`。
2. **[`.github/workflows/build-ipa.yml`](../.github/workflows/build-ipa.yml)**（运行于 `macos-15`）：
   - 三级极速依赖获取（Actions Cache → Release `deps-prebuilt-v1` → 冷启动仅首个无缓存时兜底编一次并回写缓存）。
   - `xcodegen generate --spec project.yml` 生成工程。
   - 在 iOS Simulator 执行 `GalNexusUnitTests`。
   - `xcodebuild build -sdk iphoneos -configuration Release CODE_SIGNING_ALLOWED=NO` 编译并经 `Scripts/package-ipa.sh` 产出可侧载的 `dist/GalNexus-Phase1-unsigned.ipa`（主编译阶段通常 2–4 分钟）。

---

## 八、分阶段实施路线图与验收门禁（Phase 1–8）

> **执行纪律：** 在 Phase 1～6 全部绿色构建并交付稳定 `.ipa` 前，严格禁止拉取或编译任何 Phase 7 / Phase 8 的 Win32 或 Android 模拟器源码。

1. **Phase 1（当前完成 + ECR-01 四项地基）：** 基建 + `GalCoreABI` + `GalJITManager` (JIT-First 建模) + Clean `mmap` + APK/XAPK Tier 1 流式劫持嗅探 + 分级 Entitlements + 双 CI 流水线 + 阵营 A（TyranoScript、RPG Maker MV/MZ、WebGAL、Monogatari、Twine、Light.vn Web、Construct HTML5，含套壳 Web APK 直接剥离运行）。
2. **Phase 2：** 公共多媒体底座（SDL2 + ANGLE/Metal + LGPL FFmpeg + WAMR + 硬件 ASTC 纹理压缩）+ ONScripter 全家族（含 NSLua LuaJIT）+ VNDS，验证零泄漏与多编码切换。
3. **Phase 3：** `krkrsdl2`（ANGLE/Metal）+ WAMR XP3 解密插件 + 原生高频 `.dll` 替换 + Alpha 透明视频 + 缺失插件优雅降级。
4. **Phase 4：** Ren'Py 8（单壳动态加载外部目录与 APK 资源劫持）+ 6/7 兼容层 + CPython 3.13+ JIT 开关。
5. **Phase 5：** `rlvm` + AVG32 + `xsystem35`/`xsystem4` + `EasyRPG Player` + `mkxp-z`（Ruby MRI + YJIT）。
6. **Phase 6：** 阵营 E（Artemis / CatSystem2 / BGI / Siglus / YU-RIS）逐个上游审计接入与全引擎冒烟压测。
7. **Phase 7（Tier 2 — 无系统 Windows 兼容层 `GalWin32Core`）：** 基于 Box86/Box64/Blink + 精简 Win32 HLE（`ANGLE/Metal`、`dsound/winmm`、内建日/中转区），攻克闭源 2D/轻 3D PC 独占作与 KiriKiri 闭源 `.dll` 插件。
8. **Phase 8（Tier 3 — 轻量化用户态 Android 兼容层 `GalDroidCore`）：** 融合 Twoyi AOT 底座 + ART/DEX JIT + Husk `arm64-v8a` XNU syscall 直通 + ANGLE/MoltenVK + `dynarmic` ARM32 JIT，攻克 Unity/Godot/原生 Java 安卓独占 APK。
