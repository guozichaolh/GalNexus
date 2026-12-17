# GalNexus Phase 6 前置上游可行性审计报告（阵营 E 商业逆向核心）

- **审计日期：** 2026-12-18
- **适用阶段：** Phase 6（阵营 E 5 款商业逆向引擎 + 预留扩展槽位）
- **铁律依据：** Zero-Stub Rule（严禁玩具解释器/空渲染/Mock 音频）、`GalCoreABI`（`-fvisibility=hidden` + 单 C99 导出符号）、`GalJITManager`（JIT-First 优先 + 无感免 JIT 兜底）、4GB RAM 防 Jetsam 约束与开源协议合规矩阵（[`docs/RFC-Architecture.md`](./RFC-Architecture.md)）

---

## 一、审计结论总览与分批落地策略

经过对 5 大阵营 E 候选引擎上游仓库的源码实检、构建系统核验、渲染/音频/存档管线审计与许可证交叉检查，**全部 5 款引擎均在开源社区拥有成熟、可独立运行、具备完整图形渲染与音频混音闭环的真实引擎核心（无一需使用占位壳）**。

为保证 iOS 预编译流水线耗时可控与排查颗粒度清晰，Phase 6 拆分为 **Phase 6A（3 个 C/C++ 核心）** 与 **Phase 6B（2 个 Rust + Metal/wgpu 核心）** 顺序推进：

| 批次 | 引擎 | 选定上游仓库 | 锁定 Commit (40-hex) | 协议 (SPDX) | 核心体量 | 渲染 / 音频 / 存档 / 媒体 | JIT-First 策略 | 归属目标 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| **6A** | **BGI / Ethornell** | `https://github.com/Cytlan/openbgi.git` | `e6e9e24790d72ed3c4162092062f7425e82223ab` | `GPL-2.0-only` | ~220k LOC (纯 ISO C99) | 软件 BGRA8888 帧缓冲 / `OpenBGI_AudioRead` 44.1kHz + `libvorbisfile` / FreeType (`ftfont.c`) / FFmpeg (`ffmovie.c` → 共享 FFmpeg 7.1.6) / 原生存档与 `--overlay` 重定向 | 不需要 JIT | `GalCoreBGI.xcframework` |
| **6A** | **CatSystem2** | `https://github.com/Enginehost-project/enginehost-catsystem2-plugin.git` (`main`) | `f4b11de4fedcda3cac1f75a0a1601c0595854c7e` | `GPL-3.0-or-later` | ~14.3k LOC (纯 C11) | `cs2_render_frame` + `cs2_system_draw` BGRA8888 / `cs2_audio_mix` Ogg Vorbis (`stb_vorbis`) / 完整 KCS `ScriptDecode2` VM (88 GCALLs) + `.fes` 界面 + `.cst` 剧本 + PE `V_CODE2` KIF 解密 + 多槽位存档 (`save.c`) | 不需要 JIT | `GalCoreCatSystem2.xcframework` |
| **6A** | **Artemis Engine** | `https://github.com/SIRENA-Core/artemis-compat.git` | `f5b0c73ab23d8403294e73a4a35e0d4d8e3db026` | `GPL-3.0-or-later` | ~54k LOC (C++17 CMake) | ANGLE Metal GLES2 `Compositor` (含 E-mote / HLSL→GLSL / BC7 / GlyphAtlas / 规则转场) / Apple `AudioUnit` (`audio_apple.mm`) / 共享 FFmpeg 7.1.6 视频 / ARCV v2 存档 | **LuaJIT v2.1**：有 JIT 启用 `LUAJIT_MODE_ON`，无 JIT 无感回退 ASM 解释器 `LUAJIT_MODE_OFF` | `GalCoreArtemis.xcframework` |
| **6B** | **SiglusEngine** | `https://github.com/xmoezzz/siglus_rs.git` (`crates/siglus_scene_vm`) | `04deac3433ded8b9847eb930cbdcf8249e2e39b5` | `MPL-2.0` | ~163k LOC (Rust 2024) | 原生 `wgpu` Metal 渲染管线 (`ios_host.rs` + `render/mod.rs`) / `kira` 音频 + `.omv`/MPEG2/WMV 解码 / `.pck` + `.g00` + E-mote | 不需要 JIT | `GalCoreSiglus.xcframework` |
| **6B** | **YU-RIS** | `https://github.com/NotFaceGUI/yuris-kernel.git` (`v0.6.2`) | `28eb8a352b8c86f08443f6a668a52da904f49d3d` | `GPL-3.0-or-later` | ~50k+ LOC (Rust 2021) | `yu-host-ios` C ABI + `yu-render/soft` RGBA8888 / `yu-sound` 混音 / `.ypf` (0.255–0.555) + `yu-emote` + MPEG1/YMV + `.sd` 官方互通存档 | 不需要 JIT | `GalCoreYuris.xcframework` |

---

## 二、逐引擎详细可行性审计与备选方案取舍

### 1. BGI / Ethornell（选定：`Cytlan/openbgi` @ `e6e9e24790d72ed3c4162092062f7425e82223ab`）
- **核验结论：**
  - **渲染与文字：** 纯 ISO C99 核，自带 2D 软件合成器与粒子/动画管线，输出 `32-bit BGRx`（或 16-bit RGB555）帧缓冲，无需桌面对话框或 OpenGL；字体光栅化直接接入共享 `FreeType 2.14.3`（`BGI_HAVE_FREETYPE`），内置 Shift-JIS/CP932 完整码表与 UTF-8 模式切换（`src/base/sjis.c` + `cp932.inc`）。
  - **音频与影片：** 音频通过 `OpenBGI_AudioRead` 输出 44.1kHz 立体声 PCM（BW codec 3 通过 `-DBGI_HAVE_VORBISFILE` 复用共享 `libvorbisfile`/`libvorbis`/`libogg`）；影片解码 `src/movie/ffmovie.c` 已全面升级至 FFmpeg 7 `AVChannelLayout` API（`swr_alloc_set_opts2` / `av_channel_layout_compare`），与 GalSharedDeps 的 LGPL FFmpeg `7.1.6` 零改动无缝衔接。
  - **商业兼容度：** 官方实测清单记录 25+ 款商业 BGI/Ethornell 作品为 `Very playable`（覆盖 1.492–1.69 各构建）。
  - **宿主隔离：** `include/openbgi.h` 提供完全无状态、带实例上下文指针 `user` 的 `OpenBGI_Host_t` 虚表（`OpenBGI_Files_t`、`OpenBGI_FontFiles_t`、`OpenBGI_MovieDecoder_t`），可实现多游戏顺序切换零全局状态残留，并将写入文件重定向至沙盒 `save_dir_path`。
- **未选/备选仓说明：** `xmoezzz/ethornell-rs`（Commit `333aae5f12ef1ef994c0443d79f0430e8874f752`，`MPL-2.0`，约 604k LOC Rust）在 `ethornell-app/Cargo.toml` 无条件依赖完整 `ruffle_core`/`ruffle_render_wgpu`/`wgpu`/Flash 依赖树，静态库体积与 CI 编译时间开销过大。在当前先以全量整合档覆盖前提下，`openbgi` 具备显著的 C99 体积、FFmpeg7 原生共享和可维护性优势；`ethornell-rs` 保留为 `permissive_alternate` 记录在案。

### 2. CatSystem2（选定：`Enginehost-project/enginehost-catsystem2-plugin` `main` 分支 @ `f4b11de4fedcda3cac1f75a0a1601c0595854c7e`）
- **核验结论（关键分支差异警示！）：**
  - 该仓库默认分支 `plugin-core` 停留在旧版描述（`no KCS boot, menus or saves yet`），但 **`main` 分支已推进为完整的 C11 商业级别引擎**（~14,290 LOC）：
    - `src/pe.c` + `src/kif.c` + `src/crypto.c`：从 PE 可执行文件提取 `V_CODE2` 密钥并对 `.int` / `update*.int` 进行 Blowfish/MT 解密；
    - `src/kcs.c` + `src/system.c`：完整 `ScriptDecode2` 系统脚本虚拟机（已实现 88 个核心 `GCALL` 调度，驱动标题界面、设置面板、读档菜单、系统转场）；
    - `src/fes.c` + `src/layout.c`：`.fes` 前端布局解释与按钮/热区碰撞检测；
    - `src/cst.c` + `src/scene.c` + `src/hg3.c` + `src/paint.c` + `src/render.c`：`.cst` 剧本、HG-3/PNG 解码与 `0xAARRGGBB`（小端字节序 `B, G, R, A`）合成渲染；
    - `src/audio.c` + `third_party/stb_vorbis.c`：支持 BGM / SE / PCM 语音多声道混音与淡入淡出（`cs2_audio_mix` 纯拉取回调，完美对接 `AVAudioEngine`）；
    - `src/save.c`：支持 0–21 页共百余个数字存档槽、快速存档与全局已读标记 `savegen.dat`（通过 `cs2_system_set_save_folder` 重定向到沙盒目录）。
  - **依赖极简：** 除自带 C11 源码与 `stb_truetype`/`stb_vorbis` 外，仅依赖共享 `zlib`。
- **备选仓说明：** `retrom-project/catsystem2-web` 为浏览器 JS/WebGL2 实现，`OWCramer/CatSystemKit` 为纯 Swift Package（无法暴露纯 C99 `GalCoreABI` 符号隔离与零共享符号边界）。

### 3. Artemis Engine（选定：`SIRENA-Core/artemis-compat` @ `f5b0c73ab23d8403294e73a4a35e0d4d8e3db026`）
- **核验结论：**
  - **原生 C++17 CMake 核心（`artemis::core`，~54k LOC）：** 完整实现 `pf6`/`pf8` 补丁封包链、`system.ini` 解析、`iet`/`ast`/`asb` 剧本解释、GLES2 图层合成器（`Compositor` 支持 E-mote、HLSL→GLSL 转换、BC7 解压、rules 转场与 `Snapshot` 帧捕获）、FFmpeg 7 视频播放（通过 `ARTC_ENABLE_FFMPEG=ON` 复用共享 LGPL FFmpeg `7.1.6`）、Apple 原生 CoreAudio (`audio_apple.mm`) 与 ARCV v2 / Pluto 存档。
  - **LuaJIT JIT-First 接入可行性：** 审计全仓 `lua_*` / `luaL_*` 调用集合共 76 个标准 Lua 5.1 C API 符号（包括 `luaL_traceback`、`lua_objlen`、`lua_getfenv`/`lua_setfenv`），经核对 **GalSharedDeps 中的 `LuaJIT v2.1` 100% 原生导出全部所需符号**。可通过 `patch-artemis-ios.py` 添加 `ARTC_USE_EXTERNAL_LUA` 开关直接链接共享 `libluajit.a`，在 `LuaEngine::Init` 之后依据 `GalJITManager` 状态调用 `luaJIT_setmode(L, 0, LUAJIT_MODE_ON / LUAJIT_MODE_OFF)`，兑现 JIT-First 满血与 ASM 解释器无感兜底。
  - **GLES2 → ANGLE Metal：** 启用 `ARTC_GRAPHICS_BACKEND=GLES` + `ARTC_GLES_TARGET`，由 `GalCoreArtemis` 创建 ANGLE Metal GLES 2.0 `EGLPbufferSurface` 上下文，零依赖桌面 OpenGL。
- **未选仓说明：** `OWCramer/ArtemisKit`（`2c626b385b84`，`MPL-2.0`）为 Swift Package 且强制 `.iOS(.v18)` 与自带旧版 C Lua 5.1.5，无法以 C99 `GalCoreABI` 单符号导出形态接入 iOS 16+ 隔离体系。

### 4. SiglusEngine（Phase 6B：`xmoezzz/siglus_rs` @ `04deac3433ded8b9847eb930cbdcf8249e2e39b5`）
- **核验结论：**
  - 我们已在 Phase 5A 接入同仓库的 `crates/avg32` 与 `crates/reallive`。该仓库主核心 `crates/siglus_scene_vm`（~163k LOC Rust 2024，`MPL-2.0`）提供完整 `ios_host.rs`（`siglus_ios_create` 等 C ABI）、`wgpu` 30.0.1 Metal 渲染（`UiKitWindowHandle` 直连 `CAMetalLayer` / `UIView`）、`kira` 音频、`.omv` Theora 透明视频、MPEG-1/2、WMV/VC-1 与原生存档。
  - Phase 6B 需在 `GalCoreABI` / `NativeCoreSessionCoordinator` 层配合直接传递宿主 Metal 视图/层或离屏读回桥接。

### 5. YU-RIS（Phase 6B：`NotFaceGUI/yuris-kernel` @ `28eb8a352b8c86f08443f6a668a52da904f49d3d`）
- **核验结论：**
  - 原先计划书标记 YU-RIS 暂无完整开源运行时；本次前置审计于 GitHub 发现并实检了 **`NotFaceGUI/yuris-kernel`（v0.6.2，`GPL-3.0-or-later`）**：
    - 覆盖 YU-RIS BETA 2/3/4（`0.255`–`0.495`）与官方商业 5xx 分支（`0.500`–`0.555`）；
    - 自带 `crates/yu-platform/host-ios`（`libyu_host_ios.a` 纯 C ABI：`yu_ios_init_json` / `yu_ios_tick` / `yu_ios_copy_frame` / `yu_ios_set_input` / `yu_ios_shutdown` 等，自带 `yu-render/soft` RGBA8888 光栅化与 `yu-sound` 混音、`.ypf` 封包、`.sd` 官方存档互通及 `yu-emote`）。
    - `ZQF-ReVN/RxYuris` 与 `shimamura-sakura/yuri` 保留作为格式/反编译工具链参考。

---

## 三、开源协议边界核查与扩展槽位

1. **当前构建档合规性：** `openbgi`（`GPL-2.0-only`）仅与 MIT/BSD/Zlib/LGPL 兼容；若与 `GPL-3.0-or-later` / `Apache-2.0` 核心共同存在于同一个静态全量整合包中，需在 `GalCoreDescriptor.license_spdx` 如实标注各自原始 SPDX，并在后续发布分支规划中按 [`docs/RFC-Architecture.md`](./RFC-Architecture.md) 第三节通过动态 Framework 或独立 Build Profile 分离 `GPL-2.0-only`（`OnscripterYuri`、`OpenBGI`）与 `GPL-3.0`/`Apache-2.0`（`WAMR`、`OpenSSL 3.5`、`EasyRPG`、`CatSystem2`、`Artemis`、`YU-RIS`）。
2. **预留扩展槽位（`GAL_ENGINE_MAJIRO` / `QLIE` / `NEXAS` / `ENTIS_GLS` / `LUCA_SYSTEM` / `ADVHD` / `WOLF_RPG`）：**
   - 保持在 `GalCoreABI` 注册表（`gal_core_register_vtable`）中的动态扩展槽定义，遵循 Zero-Stub 铁律，**严禁为凑数编写空核心**；后续任一引擎仅在通过同等上游可行性审计后模块化合入。
