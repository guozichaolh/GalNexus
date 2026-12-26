# GalNexus 引擎兼容性矩阵 (`COMPATIBILITY.md` · v1.3.0 体验升级与性能兼容加固版)

> 本文档随每个开发阶段推进持续更新，严格区分**已集成实测**与**规划中**状态。
>
> **v1.3.0（Build 16 · iOS 27.3 Liquid Glass & 全量体验加固版）：** 全面重构为 Apple 原生 **iOS 26 / iOS 27.3 液态玻璃（Liquid Glass）** 设计语言（`.glassEffect()` + `GlassEffectContainer` + 原生悬浮 TabBar + 浅色/深色/跟随系统 + 5 套克制光学主题 + SF Pro 排版），彻底去除 AI 霓虹堆叠；修复 5 项核心 Bug（`StorageManagerSheet` 错误缓存路径、长 CDN URL 缓存文件名超 255B、`CADisplayLink` 后台恢复 `dt` 尖峰、跨游戏对白历史串台、`WebBridgeScriptFactory` 重复读盘）；扩展 Ren'Py / KiriKiri / WebGAL / RPG Maker / ONS 自动封面识别；同时整合本地 HTTP `ETag` / `304`（RFC 9110）与 256 KiB 流式分片、完整 NW.js `fs`、Web Audio `GainNode` 主音量联动、`WKUIDelegate` `alert`/`confirm`/`prompt`、游戏库收藏/排序/时长/自定义封面/笔记/全局默认配置/存储清理备份、防自动息屏、夜间超暗压暗、悬浮宏栏、左右手镜像、单手竖屏及手动存档 `.bak` 撤销覆盖。
>
> **v1.2.0 新增高阶模拟器功能与性能/兼容性优化：** 自定义渲染分辨率（`480p`–`1080p`、`4:3` 与自定义 `320–2048px` 偶数对齐防 Jetsam）、渲染缩放倍率 (`0.5x–1.5x`)、Metal 单 Pass 着色器升级（双线性 / 像素点对点 / AMD CAS 智能锐化 + 亮度/对比度/饱和度/Gamma 实时调色）、帧率上限 (`30/60/120 FPS`) 与静止帧智能省电；音频引擎升级（音量/静音/延迟预设/后台混音、交错尾部清零防爆音及来电/耳机中断自动恢复）；新增虚拟鼠标触控板模式、可收起虚拟 PC 键盘、外部蓝牙/iPad 实体键盘桥 (`Cmd+S/L/P/K`)、金手指与运行时工具箱（RPG Maker 快捷作弊/JS 控制台/`localStorage` 在线编辑/原生编码热切换/一键释放缓存/自定义连招宏）、暂停/继续/单帧步进/软重启、退出及周期自动存档（独立自动槽 `99`）、存档导出/导入、系统离线词典查词与对白 TXT 导出、截图相册与 3 层嵌套压缩包自动解包。
>
> **v1.1.0 新增体验与模拟器功能：** 定制二次元星夜少女 App 图标与离线樱花星空站台横幅、三套二次元界面主题（樱夜星轨 / 蔚蓝学园 / 夕暮物语）；新增 360° 发光模拟摇杆 / 滑指十字键、ABXY/L/R/Start/Select 自定义按键映射与 Turbo 连发、自由拖拽排版、实体蓝牙/MFi 手柄直连（`GameController.framework`）、Slot 0–5 带缩略图多槽位即时存档（原生 + Web 双支持）、变速齿轮（`0.5x–3.0x`）、画面比例切换（等比/铺满/4:3/16:9）、CRT/LCD/护眼暖光画质滤镜及 FPS/内存遥测浮窗。
>
> **v1.0.0 生产交付加固项：** 修复 XcodeGen `info:` 覆写导致 `Info.plist` 丢失的关键缺陷（改用 `INFOPLIST_FILE` + `GENERATE_INFOPLIST_FILE: NO` 并加入 `package-ipa.sh` 发版门禁）；将 `WiFiTransferServer` 重构为 64 KiB 全程流式磁盘读写并支持 WebDAV 整文件夹导入与清理；接通系统「用 GalNexus 打开」（`.onOpenURL`）、活跃核心前台 JIT 热通知、原生核心 Slot 0 快存/快读与真实画面 PNG 截图；内置 Apache-2.0 授权 `DroidSansFallbackFull.ttf`（`GalNexusFallbackCJK.ttf`）开箱支持中日文渲染。

## 阵营 A：HTML5 / Web 引擎族（Phase 1 已集成）

| 引擎 | 运行核心 / 架构 | 当前状态 | 存档持久化 | JIT 状态 | 已知功能与限制 |
| --- | --- | --- | --- | --- | --- |
| **TyranoScript / TyranoBuilder** | `LocalGameHTTPServer` + `WKWebView` + `WebBridge` | ✅ Phase 1 已实现 | `localStorage` + `IndexedDB` 本地沙盒实时镜像 | 原生 `WKWebView` JS JIT | 支持音频自动解锁、手势映射、强制跳过视频、文字 Hook 与自定义字体注入 |
| **RPG Maker MV / MZ** | `LocalGameHTTPServer` + `WKWebView` + 虚拟按键 | ✅ Phase 1 已实现 | `localStorage` + `IndexedDB` (`rmmzsave` / `RPG File*`) 镜像 | 原生 `WKWebView` JS JIT | 支持根目录与 `www/` 双入口识别、虚拟方向键/OK/Cancel/Menu/Shift；暂不支持 PC 专有 NW.js 原生二进制扩展 |
| **WebGAL** | `LocalGameHTTPServer` + `WKWebView` + `WebBridge` | ✅ Phase 1 已实现 | `localStorage` + `IndexedDB` 镜像 | 原生 `WKWebView` JS JIT | 支持对白文本 Hook、自定义字体映射、横竖屏锁定与安全区适配 |
| **Monogatari** | `LocalGameHTTPServer` + `WKWebView` + `WebBridge` | ✅ Phase 1 已实现 | `localStorage` + `IndexedDB` 镜像 | 原生 `WKWebView` JS JIT | 支持本地 HTTP `Range` 音视频流与触控手势映射 |
| **Twine (2.x / SugarCube / Harlowe)** | `LocalGameHTTPServer` + `WKWebView` + `WebBridge` | ✅ Phase 1 已实现 | `localStorage` + `IndexedDB` 镜像 | 原生 `WKWebView` JS JIT | 自动识别单文件 HTML `<tw-storydata>` 入口 |
| **Light.vn (Web) / Construct HTML5** | `LocalGameHTTPServer` + `WKWebView` + `WebBridge` | ✅ Phase 1 已实现 | `localStorage` + `IndexedDB` 镜像 | 原生 `WKWebView` JS JIT | 需用户提供 Web 导出包（`index.html` + `c2runtime.js` / `c3runtime.js` 等） |

---

## 阵营 B：开源与跨平台主流核心（Phase 2–4 已完成）

| 引擎 | 拟集成上游核心 | 协议 | 当前状态 | 可选 JIT 策略 | 说明 |
| --- | --- | --- | --- | --- | --- |
| **NScripter / ONScripter 全家族** (EN / RU / Jh / Yuri / Ponscripter) | `YuriSizuku/OnscripterYuri` (`c8d053c`) | `GPL-2.0-only` | ✅ Phase 2 已集成 (`GalCoreONS.xcframework`) | NSLua 集成 LuaJIT：无 JIT 自动切换 `LUAJIT_MODE_OFF` 高速 ASM 解释器，有 JIT 动态开 `LUAJIT_MODE_ON` | 基于 GalNexus 虚拟 SDL2 帧缓冲与 `AVAudioEngine` 拉取驱动，支持 Shift-JIS/GBK/UTF-8 自动探测及 FFmpeg `mpegplay/avi` 内嵌视频播放 |
| **VNDS** | `chaoskagami/vndc` (`5684d3f`) | `MIT` | ✅ Phase 2 已集成 (`GalCoreVNDS.xcframework`) | 不需要 JIT | 已适配无桌面 OpenGL 的纯软件帧缓冲与自定义 CJK 回退字体路径，退出零泄漏 |
| **KiriKiri2 / KiriKiriZ** | `krkrsdl2/krkrsdl2` (`16a55558a7ef`) + `FAudio` | `MIT` | ✅ Phase 3 已集成 (`GalCoreKiriKiri.xcframework`)；Phase 7B 已打通 `.dll` 执行桥 | WAMR 可选 Fast-JIT / 解释器切换，外加 `xp3filter.wasm` 与密钥配置 | 支持 XP3 封包插件化解密、FFmpeg 音视频与 Alpha 透明视频（`vomLayer` / `AlphaMovie`）、Ogg Vorbis / MS-ADPCM / WMA 原生解码、内置 `extrans` 转场/`fstat`/`LayerEx`/`JSON`/`addFont` 替换；未知游戏目录 `.dll` 通过 `CoreABI` 路由至 `GalCoreWin32` 执行 `DllMain`/`V2Link`/`iTVPFunctionExporter`，无法解析时优雅降级防闪退 |
| **Ren'Py 8 (+ 6/7 兼容)** | `renpy/renpy` (`788ac9dd`) + `pygame_sdl2` + `cpython` (`3.12.8`) | `MIT` / `PSF-2.0` | ✅ Phase 4 已集成 (`GalCoreRenPy.xcframework`) | 默认 CPython 3.12 解释器；预留 CPython 3.13+ JIT 开关 | 支持单壳动态加载外部 `game/` 目录与 `renpy_runtime.zip`，内置 Ren'Py 6/7 `python:`/`$` 自动 Py2→3 零拷贝覆写转译及 4GB 防 Jetsam CG 缓存限制 |

> **Phase 2 新增公共底座实测状态：** SDL2 `2.32.10` + `SDL2_image` `2.8.12` + `SDL2_ttf` `2.24.0` + `SDL2_mixer` `2.8.2` + 裁剪 LGPL FFmpeg `7.1.6` + WAMR `2.4.6` + LuaJIT `v2.1` + Metal/ASTC/Alpha-Video 渲染器 + `AVAudioEngine` 拉取音频主机 + Tyranor 级 NW.js `fs`/`path` 沙盒垫片均已集成，并在 ACG 新 UI（全界面 >= 14pt 大字 + SFW 二次元 API 壁纸与 iOS 27.3 兼容适配）下完成自动化单测。
>
> **Phase 3 CI 实测与产物验证记录（commit `aac81d8`）：**
> - `Build Precompiled Deps`（Run [`49957368004`](https://github.com/guozichaolh/GalNexus/actions/runs/49957368004)，`macos-15-intel`）：`ios-arm64` 与 `ios-arm64-simulator` 双切片全部编译通过并完成 Mach-O 符号局部化审计（`libGalCoreABI.a` `strong_exported=44`，`libGalCoreONS.a`/`libGalCoreVNDS.a`/`libGalCoreKiriKiri.a` 均为 `strong_exported=1, weak_runtime=0`），产出含 `GalCoreKiriKiri.xcframework` 在内的预编译包。
> - `Build Unsigned IPA`（Run [`49958483397`](https://github.com/guozichaolh/GalNexus/actions/runs/49958483397)，`macos-26` / Xcode 26.6 / iOS 26.5 Simulator）：XcodeGen 生成成功；`GalNexusUnitTests` **17/17 全部通过**（含 `testPhase3KiriKiriCoreRegistered`、`testMultiEngineFiveSwitchZeroLeak`、`testWAMRXP3DecryptBufferTransform`、`testAPKSmartHijackAndTier3Classification`）；Release `iphoneos arm64` 编译链接成功，产出 [`GalNexus-Phase3-unsigned.ipa`](https://github.com/guozichaolh/GalNexus/actions/runs/49958483397)（ZIP Artifact `GalNexus-Phase3-unsigned-ipa` `7,863,772` bytes；`.ipa` 文件 `7.5M`，SHA256 `1f9543479c451b990fdbe5eddfafd3e142d9e26cdb3d0bc59b68f108cc50915c`）。
>
> **Phase 4 CI 实测与产物验证记录（commit `ea96db5`）：**
> - `Build Precompiled Deps`（Run [`49998836197`](https://github.com/guozichaolh/GalNexus/actions/runs/49998836197)，`macos-15-intel`，`DEPS_HASH=358e1b6c1a4961f1`）：`ios-arm64` 与 `ios-arm64-simulator` 双切片完成 OpenSSL `3.5.10` / HarfBuzz `10.4.0` / FriBidi `1.0.18` / CPython `3.12.8`（含静态 `_posixsubprocess`）与 64 个 Ren'Py/`pygame_sdl2` Cython 模块交叉编译，双切片通过 Phase 4 平台与符号局部化审计（`libGalCoreABI.a` `strong_exported=44`，`libGalCoreONS.a`/`libGalCoreVNDS.a`/`libGalCoreKiriKiri.a`/`libGalCoreRenPy.a` 均为 `strong_exported=1, weak_runtime=0`），打包 `renpy_runtime.zip`（`6.97 MB, 1378 files`，含 `_scproxy.py` 及 14 个纯 Python 运行时依赖）及 `GalNexus-Deps-ios-arm64.tar.gz`（`54M`）。
> - `Build Unsigned IPA`（Run [`50002596553`](https://github.com/guozichaolh/GalNexus/actions/runs/50002596553)，`macos-26` / Xcode `26.6` / iOS `26.5` Simulator `iPhone 17 Pro`）：XcodeGen 生成成功；`GalNexusUnitTests` **19/19 全部通过**（含 `testPhase4RenPyCoreRegistered`、`testRenPyEmbeddedPythonPy2CompatAndHighResMemoryPressure`、`testMultiEngineFiveSwitchZeroLeak`、`testAPKSmartHijackAndTier3Classification`）；Release `iphoneos arm64` 编译链接成功，产出 [`GalNexus-Phase4-unsigned.ipa`](https://github.com/guozichaolh/GalNexus/actions/runs/50002596553)（ZIP Artifact `GalNexus-Phase4-unsigned-ipa` `22,628,598` bytes；`.ipa` 文件 `22M`，SHA256 `f955325520489a9da77b1e321a9aed1638f4f8e1f736f8a2dba67f962e10268a`）。

---

## 阵营 C & D：日系经典厂牌与同人 RPG/ADV 核心（Phase 5 已完成）

| 引擎 | 上游核心与版本 | 协议 | 当前状态 | 可选 JIT 策略 | 说明 |
| --- | --- | --- | --- | --- | --- |
| **RealLive** | `xmoezzz/siglus_rs` (`crates/reallive`, `04deac3433ded8b9`) | `MPL-2.0` | ✅ Phase 5A 已集成 (`GalCoreRealLive.xcframework`) | 不需要 JIT | 纯 Rust 引擎核心，支持 Seen/G00/PDT 渲染与对白文本 Hook |
| **AVG32** | `xmoezzz/siglus_rs` (`crates/avg32`, `04deac3433ded8b9`) | `MPL-2.0` | ✅ Phase 5A 已集成 (`GalCoreAVG32.xcframework`) | 不需要 JIT | 纯 Rust 引擎核心，支持 PDT/CG 渲染与对白文本 Hook |
| **AliceSoft System 3.x** | `nunuhara/xsystem35-sdl2` (`1cd949f597c0`) | `GPL-2.0-or-later` | ✅ Phase 5A 已集成 (`GalCoreXSystem35.xcframework`) | 不需要 JIT | 接入 GalNexus 虚拟 SDL2 帧缓冲与 `AVAudioEngine` 音频拉取、Shift-JIS→UTF-8 对白 Hook |
| **AliceSoft System 4.x** | `nunuhara/xsystem4` (`f872db675204d0ac`) + `libsys4` (`5fdced55735778bb`) | `GPL-2.0-or-later` | ✅ Phase 5B 已集成 (`GalCoreXSystem4.xcframework`) | 不需要 JIT | 接入 ANGLE Metal OpenGL ES 3.0（`libEGL`/`libGLESv2`）、Flex/Bison INI 解析、`.ain`/`.afa`/`.ald` 与对白 Hook |
| **RPG Maker 2000 / 2003** | `EasyRPG/Player` (`0.8.1.1`) + `liblcf` (`0.8.1`) | `GPL-3.0-or-later` + `MIT` | ✅ Phase 5A 已集成 (`GalCoreEasyRPG.xcframework`) | 不需要 JIT | 支持 `RPG_RT.ldb`/`RPG_RT.lmt` 侦测、存档状态与音视频回调 |
| **RPG Maker XP / VX / VX Ace** | `mkxp-z/mkxp-z` (`a8f9d9ee331034b7`) + `ruby` (`3.3.7`) | `GPL-2.0-or-later` / `Ruby` | ✅ Phase 5B 已集成 (`GalCoreMkxpZ.xcframework`) | 默认静态 Ruby 3.3.7 MRI；有 JIT 动态激活 Ruby YJIT | 含 32 项静态扩展（`Init_zlib`/`Init_openssl`）与 `ruby_stdlib.zip`、ANGLE Metal ES2/3、PhysFS、OpenAL-Soft、SDL2_sound、Theora |

> **Phase 5A CI 实测记录（commit `4e15c2a`）：**
> - `Build Precompiled Deps`（Run [`50049243540`](https://github.com/guozichaolh/GalNexus/actions/runs/50049243540)）与 `Build Unsigned IPA`（Run [`50057336732`](https://github.com/guozichaolh/GalNexus/actions/runs/50057336732)，`19m19s`）：`GalNexusUnitTests` **22/22 通过**，Release `.ipa` 包大小 `40M`。
>
> **Phase 5B CI 实测与产物验证记录（commit `051b924`）：**
> - `Build Precompiled Deps`（Run [`50109094566`](https://github.com/guozichaolh/GalNexus/actions/runs/50109094566)，`macos-15`，总耗时 `46m24s`，`DEPS_HASH=47313d691a6b7e90`）：`ios-arm64` 与 `ios-arm64-simulator` 双切片全部通过 27 个主底座静态库与 10 个 Phase 5B 静态库（TurboJPEG/cglm/libffi/PhysFS/OpenAL-Soft/SDL2_sound/Theora/theoraplay/YAML/Ruby 3.3.7+YJIT）Mach-O 平台审计，全部 11 个符号局部化审计通过（`libGalCoreABI.a` `strong_exported=44, weak_runtime=0`；`GalCoreONS`/`GalCoreVNDS`/`GalCoreKiriKiri`/`GalCoreRenPy`/`GalCoreAVG32`/`GalCoreRealLive`/`GalCoreXSystem35`/`GalCoreEasyRPG`/`GalCoreXSystem4`/`GalCoreMkxpZ` 均为 `strong_exported=1, weak_runtime=0`），内置 ANGLE Metal (`angle-2026-12-11-f324db16`) `libEGL.xcframework` & `libGLESv2.xcframework`，打包 `renpy_runtime.zip`（`6.97 MB, 1378 files`）、`ruby_stdlib.zip`（`2.03 MB, 1001 files`）与 `GalNexus-Deps-ios-arm64.tar.gz`（`128M`）。
> - `Build Unsigned IPA`（Run [`50118808545`](https://github.com/guozichaolh/GalNexus/actions/runs/50118808545)，`macos-26` / Xcode `26.6` / iOS `26.5` Simulator，Job 耗时 `6m20s`）：XcodeGen 生成成功；`GalNexusUnitTests` **25/25 全部通过（0 failures，耗时 `19.732 (22.809)` 秒）**，包含 `CoreABITests` 20/20（`testPhase5BCoresRegistered`、`testPhase5BMkxpZRubyAndANGLESelftest`、`testPhase5BXSystem4ANGLEMetalGLES3Selftest`、10 核心 `testMultiEngineFiveSwitchZeroLeak` 等）、`EngineDetectorTests` 3/3（含 `testAPKSmartHijackAndTier3Classification`）、`LocalGameHTTPServerTests` 1/1 及 `WebSavePersistenceTests` 1/1；Release `iphoneos arm64` 编译打包产出 [`GalNexus-Phase5-unsigned.ipa`](https://github.com/guozichaolh/GalNexus/actions/runs/50118808545)（ZIP Artifact `GalNexus-Phase5-unsigned-ipa` `53,155,894` bytes；`.ipa` 文件 `52M`，SHA256 `699334c30c8bf74946c311393554200bf2dd7bbce23a6b692e4a7ce4e19d00d8`）。

---

## 阵营 E：现代商业逆向核心（Phase 6 已完成：6A + 6B）

> 详见前置可行性审计报告：[`docs/Phase6-Upstream-Audit.md`](./docs/Phase6-Upstream-Audit.md)。

| 引擎 | 上游核心与版本 | 协议 | 当前状态 | 可选 JIT 策略 | 说明 |
| --- | --- | --- | --- | --- | --- |
| **Artemis Engine** | `SIRENA-Core/artemis-compat` (`f5b0c73ab23d8403`) | `GPL-3.0-or-later` | ✅ Phase 6A 已集成 (`GalCoreArtemis.xcframework`) | 链接共享 LuaJIT `v2.1`：有 JIT 启用 `LUAJIT_MODE_ON`，无 JIT 无感切回 `LUAJIT_MODE_OFF` ASM 解释器 | ANGLE Metal GLES2 Pbuffer 离屏合成（E-mote / HLSL→GLSL / BC7 / 规则转场）+ Apple CoreAudio + 共享 FFmpeg `7.1.6` 视频 + ARCV v2 存档 |
| **CatSystem2** | `Enginehost-project/enginehost-catsystem2-plugin` (`main@f4b11de4fedcda3c`) | `GPL-3.0-or-later` | ✅ Phase 6A 已集成 (`GalCoreCatSystem2.xcframework`) | 不需要 JIT | 纯 C11 KCS `ScriptDecode2` VM（88 GCALLs）+ `.fes` 前端布局 + `.cst` 剧本 + HG-3/PNG BGRA8888 合成 + `cs2_audio_mix` Ogg Vorbis 混音 + PE `V_CODE2` KIF 解密 + 沙盒存档 |
| **BGI / Ethornell** | `Cytlan/openbgi` (`e6e9e24790d72ed3`) | `GPL-2.0-only` | ✅ Phase 6A 已集成 (`GalCoreBGI.xcframework`) | 不需要 JIT | 纯 ISO C99 软件 BGRA8888 帧缓冲 + `OpenBGI_AudioRead` 44.1kHz（`libvorbisfile`）+ 共享 FreeType `2.14.3` + 共享 FFmpeg `7.1.6` (`ffmovie.c`) + `--overlay` 沙盒存档（`xmoezzz/ethornell-rs` 记录为可选项） |
| **SiglusEngine** | `xmoezzz/siglus_rs` (`crates/siglus_scene_vm`, `04deac3433ded8b9`) | `MPL-2.0` | ✅ Phase 6B 已集成 (`GalCoreSiglus.xcframework`) | 不需要 JIT | 完整 Rust VM + 离屏 `wgpu` Metal 渲染管线（`Renderer::new_headless_sync` + `take_headless_frame` RGBA8888 读回）+ `kira` 音频 + `.omv`/MPEG2/WMV 解码 + `.pck`/`.g00`/E-mote + `msgbk`/`mwnd` 对白 Hook |
| **YU-RIS** | `NotFaceGUI/yuris-kernel` (`v0.6.2@28eb8a352b8c86f0`) | `GPL-3.0-or-later` | ✅ Phase 6B 已集成 (`GalCoreYuris.xcframework`) | 不需要 JIT | `yu-host-ios` C ABI + `yu-render/soft` RGBA8888 + `yu-sound` 混音 + `.ypf` (0.255–0.555) + `yu-emote` + `.sd` 官方互通存档 + Shift-JIS/GBK/Big5/UTF-8 路线映射 |
| **预留扩展槽位** | Majiro / QLIE / NeXAS / EntisGLS / Luca System / AdvHD / WOLF RPG Editor | 按实际核心评估 | 🗓️ 扩展槽已注册 | 按核心定义 | 通过 `GalCoreABI` 插件表动态挂载，严格遵守 Zero-Stub 铁律 |

> **Phase 6A CI 实测与产物验证记录：**
> - `Build Precompiled Deps`（commit `3cc4b0d`，Run [`50182577841`](https://github.com/guozichaolh/GalNexus/actions/runs/50182577841)，`macos-15`，总耗时 `29m23s`，`DEPS_HASH=34dcd16e0a09e176`）：`ios-arm64` 与 `ios-arm64-simulator` 双切片全部通过全部依赖与 14 个核心库 Mach-O 符号局部化审计（`libGalCoreABI.a` `strong_exported=44, weak_runtime=0`；全量 13 个原生核心 `GalCoreONS`/`GalCoreVNDS`/`GalCoreKiriKiri`/`GalCoreRenPy`/`GalCoreAVG32`/`GalCoreRealLive`/`GalCoreXSystem35`/`GalCoreEasyRPG`/`GalCoreXSystem4`/`GalCoreMkxpZ`/`GalCoreBGI`/`GalCoreCatSystem2`/`GalCoreArtemis` 均为 `strong_exported=1, weak_runtime=0`），打包 `GalNexus-Deps-ios-arm64.tar.gz`（`132M` / `138,061,502` bytes，SHA256 `95a1057c695c81bf5f25f058c330606e2a9981e824107854219cc181b7ae4556`）。
> - `Build Unsigned IPA`（commit `dae554e`，Run [`50187557744`](https://github.com/guozichaolh/GalNexus/actions/runs/50187557744)，`macos-26` / Xcode `26.6` / iOS `26.5` Simulator，Job 耗时 `7m38s`）：XcodeGen 生成成功；`GalNexusUnitTests` **29/29 全部通过（0 failures，耗时 `13.688 (14.337)` 秒）**，含 `CoreABITests` 24/24（`testPhase6ACoresRegistered`、`testPhase6ABGIOpenBGICoreSelftest`、`testPhase6ACatSystem2CoreSelftest`、`testPhase6AArtemisLuaJITAndANGLESelftest`、13 核心全轮换 `testMultiEngineFiveSwitchZeroLeak` 等）、`EngineDetectorTests` 3/3（含 `testAPKSmartHijackAndTier3Classification` 与 BGI/CatSystem2/Artemis 规则）、`LocalGameHTTPServerTests` 1/1 及 `WebSavePersistenceTests` 1/1；Release `iphoneos arm64` 打包产物（workflow 当前文件名 `GalNexus-Phase5-unsigned.ipa`）：ZIP Artifact `GalNexus-Phase5-unsigned-ipa`（ID `17179185185`，`54,667,496` bytes，ZIP SHA256 `3d7bed5d6e9e55d83a7d625c14d91c7c25d5147d6565fe44580bbd57c3acb6d2`），`.ipa` 大小 `53M`，SHA256 `35ed456694bdcffee9645173a0ca3687efa76982f29cf4dfcfccd8181b062a3c`。
>
> **Phase 6B CI 实测与产物验证记录：**
> - `Build Precompiled Deps`（commit `408f205`，Run [`50206951885`](https://github.com/guozichaolh/GalNexus/actions/runs/50206951885)，`macos-15`，总耗时 `45m45s`，`DEPS_HASH=c35e23ef99da3af6`）：`ios-arm64` 与 `ios-arm64-simulator` 双切片全部通过 16 个静态库 Mach-O 符号局部化审计（`libGalCoreABI.a` `strong_exported=44, weak_runtime=0`；全量 15 个原生核心含 `GalCoreSiglus`、`GalCoreYuris` 均为 `strong_exported=1, weak_runtime=0`），打包全量 19 个 XCFramework 至 `GalNexus-Deps-ios-arm64.tar.gz`（`233M` / `244,776,841` bytes，Artifact `galnexus-prebuilt-deps-c35e23ef99da3af6` ID `17189958247` / ZIP `241,608,641` bytes，ZIP SHA256 `2a10e225beab8ae9d9a676335d2416fb2150d4318d1d639d8d6cb7f2e6c5ecf7`）。
> - `Build Unsigned IPA`（commit `408f205`，Run [`50213017432`](https://github.com/guozichaolh/GalNexus/actions/runs/50213017432)，`macos-26` / iOS `26.5` Simulator `Apple iOS simulator GPU`，Job 耗时 `7m24s`）：XcodeGen 生成成功；`GalNexusUnitTests` **32/32 全部通过（0 failures，耗时 `21.851 (22.070)` 秒）**，含 `CoreABITests` 27/27（`testPhase6BCoresRegistered`、`testPhase6BSiglusWgpuMetalCoreSelftest` `1.772s`、`testPhase6BYurisRustCoreSelftest` `3.465s`、全量 15 核心轮换 `testMultiEngineFiveSwitchZeroLeak` 等）、`EngineDetectorTests` 3/3（含 Camp E 全量 APK 拆包劫持与 Tier 3 分类）、`LocalGameHTTPServerTests` 1/1 及 `WebSavePersistenceTests` 1/1；Release `iphoneos arm64` 打包产物（workflow 当前文件名 `GalNexus-Phase5-unsigned.ipa`）：ZIP Artifact `GalNexus-Phase5-unsigned-ipa`（ID `17190027767`，`72,588,533` bytes，ZIP SHA256 `f8cdc7c6ffad6071394fb41e1ca85bcb541efb0429bb4013833dafc8f486c18f`），`.ipa` 大小 `70M`，SHA256 `bd406767cb000ef3ee8fd6a27fb576eaa465e8f678e71944c3a47c60a4bd876d`。

---

## Tier 1 APK / XAPK 智能拆包劫持（Phase 1 Web + Phase 2–6 全量原生核心已激活）
- ✅ **Web 套壳 APK (Phase 1)：** 自动流式扫描 `.apk` / `.xapk` 内 `assets/www/js/rmmz_core.js` / `rpg_core.js` / `tyrano/` / `game/config.txt`，直接剥离资源交由本地 `WKWebView` 满帧运行，**不启动任何安卓兼容层**。
- ✅ **ONScripter 套壳 APK (Phase 2)：** 识别 `0.txt` / `libonscripter*.so` 等资源直连 `GalCoreONS.xcframework`。
- ✅ **KiriKiri 套壳 APK (Phase 3)：** 导入含有 `assets/*.xp3`、`assets/startup.tjs`、`assets/data/startup.tjs` 或 `libkrkr*.so` / `libtvp*.so` 的安卓 APK 时，自动剥离外层安卓壳直连原生 `GalCoreKiriKiri.xcframework`。
- ✅ **Ren'Py 套壳 / RAPT APK (Phase 4)：** 导入含有 `assets/renpy/`、`assets/x-game/`、`assets/game/*.rpa|.rpyc` 或 `librenpython.so` 的安卓 APK 时，自动剥离安卓壳并展开 `x-` RAPT 命名空间直连原生 `GalCoreRenPy.xcframework`。
- ✅ **阵营 C & D 套壳 APK (Phase 5)：** 自动识别 EasyRPG (`libeasyrpg*.so` / `RPG_RT.ldb`)、AVG32/RealLive (`Gameexe.ini` + `PDT/`/`G00/`)、AliceSoft System 3.x (`libxsystem35` / `.ald`)、System 4.x (`libxsystem4` / `.ain`/`.afa`/`System40.ini`) 及 RPG Maker XP/VX/VX Ace (`libmkxp` / `Game.rgss*`/`Scripts.r*data*`) 套壳 APK，直连对应原生 `.xcframework`。
- ✅ **阵营 E 全量原生核心套壳 APK (Phase 6A + 6B)：** 已激活 Artemis（`assets/*.pfs` / `root.pfs` / `libartemis`）、BGI（`BGI.gdb` / `ipl._bp` / `libopenbgi`）、CatSystem2（`*.int` + `*.cst`/`*.fes`/`startup.xml` / `libcatsystem2`）、SiglusEngine（`Scene.pck` / `Gameexe.dat` / `libsiglus`）与 YU-RIS（`*.ypf` / `*.ybn` / `libyu_host` / `libyuris`）套壳 APK 的 Tier 1 劫持直连，**不启动任何安卓兼容层**。

---

## Tier 2：Phase 7 — 无系统 Windows 兼容层 `GalWin32Core`（Phase 7A + 7B 已完成）

> 详见前置基座与协议审计报告：[`docs/RFC-Phase7-Win32Core.md`](./docs/RFC-Phase7-Win32Core.md)。

| 组件 / 兼容层 | 上游核心与版本 | 协议 | 当前状态 | 可选 JIT 策略 | 能力覆盖与红线落实 |
| --- | --- | --- | --- | --- | --- |
| **GalWin32Core** | `evmar/retrowin32` + `jart/blink` (`GalCoreWin32.xcframework`) | `Apache-2.0` + `ISC` | ✅ Phase 7A + 7B 已集成 | JIT-First：`jart/blink` ARM64 动态重编译（`32–48MB` `MAP_JIT` 环形缓冲上限）；无 JIT 静默回退 `JitlessDispatch` / `retrowin32` 解释器，零崩溃不弹窗 | 精简 Win32 HLE（`kernel32`/`user32`/`gdi32`/`advapi32` 单游戏隔离虚拟注册表与 INI/`ddraw`/`d3d8`·`d3d9`→ANGLE Metal GLES2 Pbuffer + 软件光栅兜底/`dsound`/`winmm`/`xaudio2_6~9`/`quartz`/`shell32`）、内置 Locale Emulator 转区（`Shift-JIS CP932` / `GBK CP936` / `Big5 CP950`）、大封包与只读段 Clean `mmap`、Tier 1/2/3 互斥 Arena 与对白文本 Hook；同步承担 KiriKiri 冷门闭源 `.dll` 执行桥（`DllMain` + `__stdcall V2Link` + `__cdecl iTVPFunctionExporter`） |

> **Phase 7A CI 实测与产物验证记录（commit `429657d`）：**
> - `Build Precompiled Deps`（Run [`50222945305`](https://github.com/guozichaolh/GalNexus/actions/runs/50222945305)，`macos-15`，`DEPS_HASH=6a2d079ec164107d`）：完成 `evmar/retrowin32` HLE 底座与 `GalCoreWin32.xcframework` 双切片构建及符号局部化审计。
> - `Build Unsigned IPA`（Run [`50229226282`](https://github.com/guozichaolh/GalNexus/actions/runs/50229226282)，`macos-26`）：`GalNexusUnitTests` **34/34 全部通过**（含真实 Shift-JIS Win32 PE32 视觉小说 Demo `testPhase7ARealShiftJISWin32VisualNovelPE32Demo`）；Release `iphoneos arm64` `.ipa` 大小 `71M`，SHA256 `4236270b1bd6eabaceb198cdd2868778f48bc06dcc5bdb0313f86b1d6004fbd2`。
>
> **Phase 7B CI 实测与产物验证记录（commit `3492bd5`）：**
> - `Build Precompiled Deps`（Run [`50275890489`](https://github.com/guozichaolh/GalNexus/actions/runs/50275890489)，`macos-15`，总耗时 `47m1s`，`DEPS_HASH=dc76df43897c1c2e`）：完成 `jart/blink` ARM64 JIT 与 ANGLE Metal D3D8/9 后端双切片交叉编译；`ios-arm64` 与 `ios-arm64-simulator` 双切片通过全量符号审计（`libGalCoreABI.a` `strong_exported=47, weak_runtime=0`；全量 16 个原生/兼容层核心含 `GalCoreWin32` 均为 `strong_exported=1, weak_runtime=0`，共 20 个 `.xcframework`），打包 `GalNexus-Deps-ios-arm64.tar.gz`（`237M`）并发布至 `deps-prebuilt-v1`。
> - `Build Unsigned IPA`（Run [`50283447471`](https://github.com/guozichaolh/GalNexus/actions/runs/50283447471)，`macos-26` / iOS `26.5` Simulator，Job 耗时 `8m50s`）：XcodeGen（版本 `0.7.5`）生成成功；`GalNexusUnitTests` **37/37 全部通过（0 failures，耗时 `22.020 (22.649)` 秒）**，完整覆盖 `CoreABITests` 32/32（含 `testPhase7ARealShiftJISWin32VisualNovelPE32Demo` `0.103s`、`testPhase7AWin32CoreRegistered` `0.002s`、`testPhase7BBlinkJITAndNonJITFallbackConsistency` `0.028s`、`testPhase7BKiriKiriColdDLLPluginBridge` `0.019s`、`testPhase7BWin32D3D9AngleMetalRendering` `0.578s`）、`EngineDetectorTests` 3/3、`LocalGameHTTPServerTests` 1/1 及 `WebSavePersistenceTests` 1/1；Release `iphoneos arm64` 打包产物（workflow 当前文件名 `GalNexus-Phase5-unsigned.ipa`）大小 `71M`，SHA256 `46437511a674164860c778700d3f2153ee137086b17ddc5816fa3eb690ebc3a4`（ZIP Artifact SHA256 `e1a77353b9976b7dab54ff92064c6746681db005394bd46d286161f16b2c110c`）。

---

## Tier 3：Phase 8 — 轻量化用户态 Android 兼容层 `GalDroidCore`（Phase 8a + 8b 全部完成）

> 详见前置开源基座与协议审计报告：[`docs/RFC-Phase8-DroidCore.md`](./docs/RFC-Phase8-DroidCore.md)。

| 组件 / 运行路径 | 上游核心与版本 | 协议 | 当前状态 | 可选 JIT / 免 JIT 策略 | 能力覆盖与红线落实 |
| --- | --- | --- | --- | --- | --- |
| **GalDroidCore (Phase 8a ARM64 + Pure DEX)** | `Leviidev/Husk` (`a1c8039673101202e96566110d407ff9408cd3a1`) + `KhronosGroup/MoltenVK` (`v1.4.2`) + ANGLE Metal (`libEGL`/`libGLESv2`) | `GPL-2.0-or-later` + `Apache-2.0` | ✅ Phase 8a 已集成 (`GalCoreDroid.xcframework` + `MoltenVK.xcframework`) | **JIT-First：** 启用 `tl_xmem` 双视图映射与 `32–48MB` 代码缓存上限直行加载 `lib/arm64-v8a/*.so`；**无感免 JIT：** 静默加载 AOT Mach-O dylib 或切换纯 C Dalvik DEX VM (`tl_dex`) + ANGLE/CG 光栅兜底，零弹窗不闪退 | 严禁内置完整 Android/OS 镜像；Clean `mmap` 只读挂载 `base.apk`（`ArchiveImportService` 免解包占双倍磁盘）、Tier 1 劫持优先不拉起 Android 层；XNU Linux `svc #0` / `x18` TLS 重写与 Bionic/NDK 垫片（`ANativeActivity` / `ANativeWindow` `/ <=2048px` 上限 / `AInputQueue` / `OpenSL ES` / `AAudio` / Unity / Godot）；`.tier3Android` 互斥 Arena 与 < 1.3GB 内存控制 |
| **ARM32→ARM64 动态重编译 (Phase 8b `armeabi-v7a`)** | `azahar-emu/dynarmic` (`a46601580d5512d324104f985b5f0209dc980ddc`) + `husk-tl-arm32.c` | `0BSD` + `GPL-2.0-or-later` | ✅ Phase 8b 已集成 (`GalCoreDroid.xcframework`) | **JIT-First：** 启用 `dynarmic` ARM32→ARM64 动态重编译（`32–48MB` 环形代码缓存上限）；**无感免 JIT：** `gal_dynarmic_a32_run` 返回 `false` 并静默回退 `husk-tl-arm32` 纯 C ARM32 解释器（不分配 `MAP_JIT`/`PROT_EXEC`） / 引导 Tier 1 拆包 | 补齐仅含 32 位 `lib/armeabi-v7a/*.so` 的古董独占 Android APK；完整覆盖 Linux EABI `SVC #0`（`__NR_getpid` / `write` / `read` / `mmap2` / `clock_gettime` 等）、`ANativeWindow`（<=2048px）、`AInputQueue`、`AAudio`（三重防死锁停机：`wrap_aa_stop`/`wrap_aa_close` 释放 `Glk` 并完整保存恢复 `a32_cpu`+IT、`try_to_lock` 防 `state.mutex` 死锁、`gal_droid_teardown` 优先汇合音频泵线程）及 `BLX reg` 掩码修复（`0x0FFFFFD0u`，`GALNEXUS_HUSK_IOS_PATCHED_V4`） |

> **Phase 8a CI 实测与产物验证记录：**
> - `Build Precompiled Deps`（commit `b3c4c1b`，Run [`50302377411`](https://github.com/guozichaolh/GalNexus/actions/runs/50302377411)，`macos-15`，总耗时 `46m55s`，`DEPS_HASH=b92275176f972798`）：完成 `Leviidev/Husk` 独立 `translation-layer` / `translation-layer-next` 与 `MoltenVK` `v1.4.2`（`MoltenVK-all.tar` SHA256 校验通过，Simulator `arm64` 单架构瘦身）双切片交叉编译；`ios-arm64` 与 `ios-arm64-simulator` 双切片全部通过符号局部化审计（`libGalCoreABI.a` `strong_exported=47, weak_runtime=0`；全量 17 个原生/兼容层核心含 `libGalCoreDroid.a` 均为 `strong_exported=1, weak_runtime=0`，共 22 个 `.xcframework`：`GalCoreABI`、`GalSharedDeps`、`libEGL`、`libGLESv2`、`MoltenVK` 及 17 个核心），打包 `GalNexus-Deps-ios-arm64.tar.gz`（`242M`）并发布至 `deps-prebuilt-v1` 与 cache `galnexus-deps-ios-arm64-b92275176f972798`。
> - `Build Unsigned IPA`（commit `11e7bcf`，Run [`50312273195`](https://github.com/guozichaolh/GalNexus/actions/runs/50312273195)，`macos-26` / `macos-26-arm64`，Job 耗时 `3m48s`）：XcodeGen（版本 `0.8.0` / build `10`）命中 `DEPS_HASH=b92275176f972798` 预编译缓存并生成工程；`GalNexusUnitTests` **41/41 全部通过（0 failures，耗时 `14.275 (15.692)` 秒）**，完整覆盖 `CoreABITests` 36/36（含全量 16 核心 `testMultiEngineFiveSwitchZeroLeak` 及 4 项 Phase 8a 专项测试：`testPhase8ADroidCoreRegistered` `0.003s` 验证 ANGLE + MoltenVK 就绪、`testPhase8ATier1APKHijackNeverLaunchesDroidCore` `0.007s` 实盘 ZIP `.apk` 验证 Tier 1 拆包不拉起 `GalDroidCore`、`testPhase8AReal64BitAndroidNDKAPKRenderTouchAudioAndMemory` `0.081s` 实测 AArch64 ELF64 `ANativeActivity_onCreate` 执行 `x18` TLS 重映射 + Linux `svc #0` `getpid()` + `ANativeWindow` 渲染 + OpenSL ES 48kHz 440Hz 发声 + `AInputQueue` 触控重绘及 `< 1.3GB` 内存退场、`testPhase8AMoltenVKVulkanAvailabilityAndDEXNonJITFallback` `0.011s` 验证无 JIT 纯 DEX 035 零崩溃启动）、`EngineDetectorTests` 3/3、`LocalGameHTTPServerTests` 1/1 及 `WebSavePersistenceTests` 1/1；Release `iphoneos arm64` 打包产物（workflow 当前文件名 `GalNexus-Phase5-unsigned.ipa`）大小 `73M`，SHA256 `c17b6573922bd38704978a2deef8c56c4ecfb648742b9087a61be2af4a9bf093`（ZIP Artifact `GalNexus-Phase5-unsigned-ipa` ID `17233449516`，`75,635,068` bytes，ZIP SHA256 `bb9355e3bafed7a89161616c058e259d0a31685253cbbf2f6f2ff97c15e4f083`）。
>
> **Phase 8b CI 实测与产物验证记录（commit `c4fa895`，v0.8.5）：**
> - **核心修复链路：**
>   - `856ac89`（`GALNEXUS_HUSK_IOS_PATCHED_V3`）：根除 `gal_droid_teardown()` → `tl_na_stop()` → `onDestroy`（持 `Glk` 与 `state.mutex`）→ `AAudioStream_requestStop`/`close`（`pthread_join(aaudio-pump)`）↔ `a32_aaudio_cb` 的 AB-BA 死锁（`wrap_aa_stop`/`wrap_aa_close` 释放 `Glk`、`a32_call_inner` 保存/恢复完整 `a32_cpu`+IT 状态、`gal_dynarmic_a32_run` 改 `std::try_to_lock`、`gal_core_droid.c` 优先停音频线程）。
>   - `c4fa895`（`GALNEXUS_HUSK_IOS_PATCHED_V4`）：修复 Husk 上游 `husk-tl-arm32.c:1557` 中 `bx/blx reg` 掩码（`0x0FFFFFF0u` → `0x0FFFFFD0u`），使无 JIT 纯 C 解释器正确分派 ARM32 `BLX reg` 指令。
> - `Build Precompiled Deps`（commit `c4fa895`，Run [`50428338816`](https://github.com/guozichaolh/GalNexus/actions/runs/50428338816)，`macos-15`，总耗时 `49m44s` / Job `49m40s`，`DEPS_HASH=f87b43713a6df569`）：`Husk iOS patches ensured (17 files updated, marker=GALNEXUS_HUSK_IOS_PATCHED_V4)`；`ios-arm64` 与 `ios-arm64-simulator` 双切片全部 18 库通过 Mach-O 符号局部化审计（`libGalCoreABI.a` `strong_exported=47, weak_runtime=0`；全量 17 个核心含 `libGalCoreDroid.a` 均为 `strong_exported=1, weak_runtime=0`）；打包 `renpy_runtime.zip`（`6.97 MB, 1378 files`）、`ruby_stdlib.zip`（`2.03 MB, 1001 files`）与 `GalNexus-Deps-ios-arm64-f87b43713a6df569.tar.gz`（`244M` / `255,395,406` bytes，Release Asset ID `RA_kwDOWV5c084146IE`，SHA256 `f6a33d911132bbbcb8e1db3b163b8cc6bcaf0cbb40fe6b3e24f3fa5da7f73051`；Workflow Artifact `galnexus-prebuilt-deps-f87b43713a6df569` ID `17286852881`，ZIP `251,900,316` bytes，ZIP SHA256 `dca4be25ca76c10429f55f91f93b722a35387dd0666ee22304833cd4004a7d37`）。
> - `Build Unsigned IPA`（commit `c4fa895`，`workflow_run` Run [`50433511901`](https://github.com/guozichaolh/GalNexus/actions/runs/50433511901)，`macos-26-arm64` / `Xcode 26.6` / `iPhoneSimulator26.5.sdk` / `xcodegen 2.49.0`，总耗时 `10m58s` / Job `10m54s`）：命中 `galnexus-deps-ios-arm64-f87b43713a6df569` 缓存；`GalNexusUnitTests` **44/44 全部通过（0 failures，耗时 `24.375 (24.980)` 秒）**，覆盖：
>   - `CoreABITests` 39/39（`24.001 (24.556)` 秒）：含全部 Phase 8a 专项（`testPhase8ADroidCoreRegistered` `0.090s`、`testPhase8AMoltenVKVulkanAvailabilityAndDEXNonJITFallback` `0.050s`、`testPhase8AReal64BitAndroidNDKAPKRenderTouchAudioAndMemory` `0.124s`、`testPhase8ATier1APKHijackNeverLaunchesDroidCore` `0.018s`）及全部 3 项 Phase 8b 专项：
>     - `testPhase8B32BitAPKDetectionAndTier1HijackPriority`（`0.010s`）：验证纯 32 位 `armeabi-v7a` APK 归类 Tier 3 且带 Tier 1 资源的 32 位 APK 仍优先劫持至原生核心。
>     - `testPhase8BDynarmicSelftestAnd4GBCodeCacheCap`（`0.007s`）：断言校验 `Dynarmic=JIT(48MB)` / `JIT=on (48MB)` 与 `Dynarmic=off(Pure-C A32 fallback cap=32MB)` / `JIT=off (32MB)` 双状态。
>     - `testPhase8BDynarmicJITAndNonJITFallbackConsistency`（`0.151s`）：同一份真实 ARMv7-A ELF32 APK 在 `useJIT=true`（Dynarmic JIT）与 `useJIT=false`（Husk Pure-C 解释器）下**双路径全部跑通** `a32: mapped libgal32demo.so at guest 0x100000 (20 KiB), 103 imports` → `a32: ANativeActivity_onCreate` → `a32: GalDemo32: ARM32 NDK svc+getpid OK` → `aaudio: stream opened (48000 Hz, 2 channels, 16-bit, data callback, burst 1024)` → `a32: lifecycle delivered` → `a32: GalDemo32: ARM32 NDK touch->cyan`（x2）+ `peakAudio > 0.05` + `< 1.3GB` 内存退场零死锁（首帧非静音波形日志 `aaudio: the game's first non-silent burst (byte 0)` 由 JIT 路径打印）。
>   - `EngineDetectorTests` 3/3（`0.049 (0.056)` 秒）、`LocalGameHTTPServerTests` 1/1、`WebSavePersistenceTests` 1/1。
> - Release `iphoneos arm64` 打包产物（workflow 当前文件名 `GalNexus-Phase5-unsigned.ipa`）：大小 `74M`，SHA256 `7a25c0b1f2ca9de0db7b9c5ab90f2fa0e090f1d89b23792b9fc7e80defe4b837`；ZIP Artifact `GalNexus-Phase5-unsigned-ipa`（ID `17287327528`，`76,198,107` bytes，ZIP SHA256 `28bd31900683bd6ff1804297bda380e8bbf56c4ae1665d0d77aafeacbf31fdfa`）。

---

## Phases 1–8 全阶段收官总览矩阵

| 阶段 | 核心 / 能力范围 | 关键 XCFramework 产物 | 最终验证基线（CI 实测） | 状态 |
| --- | --- | --- | --- | --- |
| **Phase 1** | 阵营 A HTML5/Web 全家桶（Tyrano / RPG Maker MV·MZ / WebGAL / Monogatari / Twine / Light.vn·Construct）+ 本地 HTTP `Range` 服务 + 存档镜像 + APK Web 劫持 | App 原生 `WKWebView` + `WebBridge` | `LocalGameHTTPServerTests` / `WebSavePersistenceTests` / `EngineDetectorTests` 全绿 | ✅ 完成 |
| **Phase 2** | NScripter/ONScripter 全家族 + VNDS + 公共底座（SDL2 2.32.10 / FFmpeg 7.1.6 / WAMR 2.4.6 / LuaJIT v2.1 / Metal 渲染 / AVAudioEngine） | `GalCoreABI`, `GalSharedDeps`, `GalCoreONS`, `GalCoreVNDS` | 符号局部化审计通过；多核心轮换零泄漏 | ✅ 完成 |
| **Phase 3** | KiriKiri2 / KiriKiriZ（XP3 插件化解密 / WAMR `xp3filter.wasm` / Alpha 透明视频） | `GalCoreKiriKiri` | Run `49958483397`：17/17 通过，IPA `7.5M` | ✅ 完成 |
| **Phase 4** | Ren'Py 8（含 6/7 Py2→3 兼容）+ CPython 3.12.8 + `pygame_sdl2` + `renpy_runtime.zip` | `GalCoreRenPy` | Run `50002596553`：19/19 通过，IPA `22M` | ✅ 完成 |
| **Phase 5A** | RealLive + AVG32（Rust `siglus_rs`）+ AliceSoft System 3.x + RPG Maker 2000/2003（EasyRPG） | `GalCoreRealLive`, `GalCoreAVG32`, `GalCoreXSystem35`, `GalCoreEasyRPG` | Run `50057336732`：22/22 通过，IPA `40M` | ✅ 完成 |
| **Phase 5B** | AliceSoft System 4.x + RPG Maker XP/VX/VX Ace（`mkxp-z` + Ruby 3.3.7/YJIT）+ ANGLE Metal GLES3 | `GalCoreXSystem4`, `GalCoreMkxpZ`, `libEGL`, `libGLESv2` | Run `50118808545`：25/25 通过，IPA `52M` | ✅ 完成 |
| **Phase 6A** | Artemis Engine（LuaJIT + ANGLE）+ CatSystem2（KCS VM）+ BGI/Ethornell（OpenBGI） | `GalCoreArtemis`, `GalCoreCatSystem2`, `GalCoreBGI` | Run `50187557744`：29/29 通过，IPA `53M` | ✅ 完成 |
| **Phase 6B** | SiglusEngine（Rust + `wgpu` Metal 离屏）+ YU-RIS（Rust `yu-host-ios`） | `GalCoreSiglus`, `GalCoreYuris` | Run `50213017432`：32/32 通过，IPA `70M` | ✅ 完成 |
| **Phase 7 (7A+7B)** | Tier 2 无系统 Win32 兼容层（`retrowin32` + `jart/blink` ARM64 JIT + ANGLE D3D8/9 + 转区 + KiriKiri `.dll` 桥） | `GalCoreWin32` | Run `50283447471`：37/37 通过，IPA `71M` | ✅ 完成 |
| **Phase 8a** | Tier 3 轻量化 Android 兼容层（`Leviidev/Husk` ARM64 零转译 + Pure DEX 零 JIT + ANGLE + MoltenVK v1.4.2） | `GalCoreDroid`, `MoltenVK` | Run `50312273195`：41/41 通过，IPA `73M` | ✅ 完成 |
| **Phase 8b** | ARM32→ARM64 `azahar-emu/dynarmic` JIT + `husk-tl-arm32` 纯 C 兜底（完整 NDK/SVC/AAudio + 三重防死锁 + `BLX` 修复） | `GalCoreDroid`（共 **22 个 XCFramework** / **17 个核心**） | Run `50433511901`：**44/44 全绿**，IPA `74M` | ✅ 完成 |

> **全局收官指标汇总（截至 commit `c4fa895`）：** 阵营 A Web 全家桶 + **17 个原生/兼容层核心** → **22 个双切片 `.xcframework`**（`GalCoreABI` `strong_exported=47, weak_runtime=0`；17 个核心均为 `strong_exported=1, weak_runtime=0`）；**`GalNexusUnitTests` 44/44 全绿（0 failures）**；严格遵循 Zero-Stub、`project.yml`+XcodeGen 生成、JIT-First + 无感免 JIT 兜底与 4GB RAM 防 Jetsam 5 条红线。
