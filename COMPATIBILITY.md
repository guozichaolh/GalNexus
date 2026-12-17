# GalNexus 引擎兼容性矩阵 (`COMPATIBILITY.md`)

> 本文档随每个开发阶段推进持续更新，严格区分**已集成实测**与**规划中**状态。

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
| **KiriKiri2 / KiriKiriZ** | `krkrsdl2/krkrsdl2` (`16a55558a7ef`) + `FAudio` | `MIT` | ✅ Phase 3 已集成 (`GalCoreKiriKiri.xcframework`) | WAMR 可选 Fast-JIT / 解释器切换，外加 `xp3filter.wasm` 与密钥配置 | 支持 XP3 封包插件化解密、FFmpeg 音视频与 Alpha 透明视频（`vomLayer` / `AlphaMovie`）、Ogg Vorbis / MS-ADPCM / WMA 原生解码、内置 `extrans` 转场/`fstat`/`LayerEx`/`JSON`/`addFont` 替换，未实现闭源 `.dll` 优雅降级防闪退 |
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

## 阵营 E：现代商业逆向核心（Phase 6 前置审计接入）

| 引擎 | 拟审计候选仓库 | 当前状态 | 可选 JIT 策略 | 审计要点 |
| --- | --- | --- | --- | --- |
| **Artemis Engine** | `OWCramer/ArtemisKit` (`MPL-2.0`) | 🗓️ Phase 6（嗅探已就绪） | LuaJIT（ASM 解释器 / JIT 切换） | 确认脚本覆盖面与 Metal 音频同步能力 |
| **CatSystem2** | `Enginehost-project/enginehost-catsystem2-plugin` | 🗓️ Phase 6（嗅探已就绪） | WAMR 插件解密可选 | 审计 `.cst`/`.hg3`/音频管线完整度 |
| **BGI / Ethornell** | `xmoezzz/ethornell-rs` / `Cytlan/openbgi` | 🗓️ Phase 6（嗅探已就绪） | 不需要 JIT | 审计 Rust/C 核心指令集与图形覆盖 |
| **SiglusEngine** | `xmoezzz/siglus_rs` (`MPL-2.0`) | 🗓️ Phase 6（嗅探已就绪） | 不需要 JIT | 审计 `.pck`/`.omv` 播放与存档完整性 |
| **YU-RIS** | 暂无完整开源运行时（`RxYuris` / `yuri` 仅工具链） | 🗓️ Phase 6（嗅探已就绪） | 待定 | 需先完成规范审计并确认可运行核心再合并 |
| **预留扩展槽位** | Majiro / QLIE / NeXAS / EntisGLS / Luca System / AdvHD / WOLF RPG Editor | 🗓️ 扩展槽已注册 | 按核心定义 | 通过 `GalCoreABI` 插件表动态挂载 |

---

## Tier 1 APK / XAPK 智能拆包劫持（Phase 1 Web + Phase 2–5 原生核心已激活）
- ✅ **Web 套壳 APK (Phase 1)：** 自动流式扫描 `.apk` / `.xapk` 内 `assets/www/js/rmmz_core.js` / `rpg_core.js` / `tyrano/` / `game/config.txt`，直接剥离资源交由本地 `WKWebView` 满帧运行，**不启动任何安卓兼容层**。
- ✅ **ONScripter 套壳 APK (Phase 2)：** 识别 `0.txt` / `libonscripter*.so` 等资源直连 `GalCoreONS.xcframework`。
- ✅ **KiriKiri 套壳 APK (Phase 3)：** 导入含有 `assets/*.xp3`、`assets/startup.tjs`、`assets/data/startup.tjs` 或 `libkrkr*.so` / `libtvp*.so` 的安卓 APK 时，自动剥离外层安卓壳直连原生 `GalCoreKiriKiri.xcframework`。
- ✅ **Ren'Py 套壳 / RAPT APK (Phase 4)：** 导入含有 `assets/renpy/`、`assets/x-game/`、`assets/game/*.rpa|.rpyc` 或 `librenpython.so` 的安卓 APK 时，自动剥离安卓壳并展开 `x-` RAPT 命名空间直连原生 `GalCoreRenPy.xcframework`。
- ✅ **阵营 C & D 套壳 APK (Phase 5)：** 自动识别 EasyRPG (`libeasyrpg*.so` / `RPG_RT.ldb`)、AVG32/RealLive (`Gameexe.ini` + `PDT/`/`G00/`)、AliceSoft System 3.x (`libxsystem35` / `.ald`)、System 4.x (`libxsystem4` / `.ain`/`.afa`/`System40.ini`) 及 RPG Maker XP/VX/VX Ace (`libmkxp` / `Game.rgss*`/`Scripts.r*data*`) 套壳 APK，直连对应原生 `.xcframework`。
- 🗓️ **阵营 E 原生引擎套壳 APK (Phase 6)：** 已在嗅探器中识别 Artemis (`*.pfs`) 等特征，将随 Phase 6 引擎核心落地激活 Tier 1 劫持。

---

## Tier 2：Phase 7 — 无系统 Windows 兼容层 `GalWin32Core`（规划中，严格延后至 Phase 1–6 全绿后启动）
- **定位：** 闭源 2D / 轻 3D PC 独占视觉小说（`.exe` PE）与 KiriKiri 闭源 `.dll` 插件执行器（严禁内置完整 Windows 镜像）。
- **架构：** Box86 / Box64 / Blink (`MIT`/`ISC`) 用户态 x86/x86_64 → ARM64 JIT（无 JIT 回退解释器）+ 精简 Win32 HLE（`kernel32`/`user32`/`gdi32`/`ddraw`/`d3d8/9→ANGLE`/`dsound/winmm` + Shift-JIS/GBK 转区）。

---

## Tier 3：Phase 8 — 轻量化用户态 Android 兼容层 `GalDroidCore`（规划中，严格延后至 Phase 1–6 全绿后启动）
- **定位：** Unity / Godot / 原生 Java 等真·安卓独占 APK（严禁内置完整 Android/LineageOS 镜像，无内核、无桌面、无 GMS）。
- **架构：** Twoyi AOT 底座 + JIT-First ART/DEX 运行时 JIT + Husk `arm64-v8a` XNU syscall 直通 + ANGLE / MoltenVK (`Apache-2.0`) + `dynarmic` (`0BSD`) ARM32 → ARM64 JIT（兼容 `armeabi-v7a`）。
