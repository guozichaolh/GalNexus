# RFC — Phase 8: Tier 3 轻量化用户态 Android 兼容层 `GalDroidCore`

> 状态：**执行方案（8a + 8b）**（2026-12-18）  
> 前置：Phase 1–7（含 Phase 7B）全部 CI 跑绿（`origin/main` @ `6f344f9`，20 XCFrameworks，`GalNexusUnitTests` 37/37）。  
> 约束：**严禁内置完整 Android / LineageOS / QEMU 整机系统镜像**；Tier 1 APK 智能拆包劫持永远优先拦截，仅真·安卓独占 APK（Unity / Godot / NDK `NativeActivity` / `GameActivity` / 纯 DEX）进入 `GalDroidCore`。

---

## 1. 目标与验收标准（摘自 SPEC）

| 项 | SPEC 要求 |
|---|---|
| 定位 | 仅运行未命中 Tier 1 智能拆包劫持的真·安卓独占 APK（无内核、无 SystemUI、无 GMS 服务） |
| 64 位直通 | `lib/arm64-v8a/*.so` 利用苹果芯片 ARM64 同构优势做**零 CPU 转译直通**，用户态拦截 Linux `svc #0` 与 Bionic libc 调用并转发至 Darwin/XNU |
| AOT + JIT | 融合 Twoyi 风格 AOT 底座与运行时 **JIT-First** 主路径；无 JIT 时由 AOT / Dalvik DEX 解释器无感兜底，零弹窗阻断、零崩溃 |
| Framework & 媒体 | `Activity` / `NativeActivity` / `SurfaceView` / `GLSurfaceView`、`AssetManager`（Clean `mmap` APK）、`OpenSL ES` / `AAudio` / `AudioTrack` → CoreAudio、`InputEvent`、沙盒 `/sdcard/Android/data`；OpenGL ES → **ANGLE Metal**、Vulkan → **MoltenVK Metal** |
| Phase 8a vs 8b | **8a：** `arm64-v8a` 零转译直通 + AOT 底座 + Dalvik DEX 解释 + ANGLE/MoltenVK；**8b：** 开源 ARM32 → ARM64 JIT 补全仅含 `armeabi-v7a` 的古董独占 APK |
| 4GB RAM 红线 | APK 只读 Clean `mmap`；Surface 纹理 `<= 2048px`；JIT 代码缓存 `32–48MB` 上限；`.tier3Android` 与 `.tier1NativeOrWeb`/`.tier2Win32` 严格互斥；退出 `< 80MB` |
| 验收标准 | ① 打包壳 APK 自动命中 Tier 1 拆包绝不拉起安卓兼容层；② 真实 64 位 Android NDK/Unity 测试 APK 以 `< 1.3GB` `phys_footprint` 流畅渲染、响应触控与发声并完整回收（8b 追加真实 32 位 `armeabi-v7a` APK JIT + 非 JIT 兜底测试） |

---

## 2. 上游开源基座与协议可行性审计（GitHub API 实测，2026-12-18）

| 候选仓库 | 固定版本 / Commit | 开源协议 | 核心能力评估 | iOS ARM64 适配度 | 审计结论 |
|---|---|---|---|---|---|
| **`Leviidev/Husk`** | `a1c8039673101202e96566110d407ff9408cd3a1` | **GPL-2.0-or-later**（源码头显式标注 `SPDX-License-Identifier: GPL-2.0-or-later`） | **`src/translation-layer/` + `src/translation-layer-next/` 与 QEMU/LineageOS 完整解耦**，专为 iOS 16–27 arm64 打造：① 零转译 `arm64-v8a` ELF64 加载器（`husk-tl-ld.c`，16 KiB 页对齐/混合页切割、`x18` 虚拟寄存器重写、内联 `svc #0` 改写、`tpidr_el0`/`ctr_el0` 重定向）；② Husk 3.2 AOT Mach-O dylib 生成与加载（`husk-tl-aot.c`、`tl_aot_make_dylib`）；③ 完整 Bionic libc + NDK HLE（`ALooper`、`AChoreographer`、`AAssetManager` ZIP64 mmap、`ANativeWindow`、`AInputQueue`、`OpenSL ES`、`AAudio`）；④ NativeActivity / GameActivity / Unity / Godot / 独立 C Dalvik DEX 虚拟机 + Canvas Framework（`husk-tl-dex.c`、`husk-tl-framework.c`、`husk-tl-dvm*.c`）；⑤ 内置 ARM32/Thumb 解释器（`husk-tl-arm32.c`，8b 非 JIT 兜底） | **原生 iOS arm64 + Simulator arm64（C + ObjC ARC）**；仅需 iOS SDK（`-lz`、`-lresolv`、`-lsqlite3`、`AudioToolbox`、`CoreText`、`CoreGraphics`、`ImageIO`、`WebKit`、`VideoToolbox`、`CoreMedia`、`CoreVideo`、`Accelerate`、`Metal`、`QuartzCore`、`Security`）+ 已有 `libEGL`/`libGLESv2` + `MoltenVK` | ✅ **Phase 8a 主核心（仅截取翻译层，严禁拉入 QEMU / LineageOS / PS4 模块）** |
| **`KhronosGroup/MoltenVK`** | `v1.4.2`（`5189f8de86ec365860f63bf1da736815cfaea5cd`） | **Apache-2.0** | Vulkan 1.2/1.3 到 Metal 的标准转换层；配合 `husk-tl-vulkan.m` 自动将 `VK_KHR_android_surface` 映射为 `VK_EXT_metal_surface`（`CAMetalLayer`） | **`MoltenVK-all.tar`**（`180MB`，SHA256 `562a15a29bc358446a56a4091c5f7e08f604184187c1d34f712148b61ef17276`）同时包含 `ios-arm64` 与 `ios-arm64_x86_64-simulator`，裁剪 Simulator x86_64 切片后封装为双切片 `MoltenVK.xcframework` | ✅ **Phase 8a Vulkan 后端（通过，替代仅含真机切片的 `MoltenVK-ios.tar`）** |
| **`azahar-emu/dynarmic`** | `a46601580d5512d324104f985b5f0209dc980ddc`（v6.7.0） | **0BSD** | C++20 `A32` ARM32/Thumb → ARM64 动态重编译器；支持 `DYNARMIC_FRONTENDS=A32`、`DYNARMIC_ENABLE_NO_EXECUTE_SUPPORT=ON`（iOS W^X 双视图）、自带 `mcl`/`oaknut`/`robin-map` | 交叉编译为 `ios-arm64` / `ios-arm64-simulator` 静态库（复用 `GalSharedDeps` 中的 `fmt`），挂载至 `husk-tl-arm32.c` 的 256 MiB `Gmem` 与 `IMP_BASE` 跳板 | ✅ **Phase 8b ARM32→ARM64 JIT（审计通过，按路线图在 8b 接入）** |
| `twoyi/twoyi` | `0.5.4`（`dd052a07a812`） | MPL-2.0 | Android-on-Android 容器（依赖宿主 Android Linux 内核 `ashmem`/binder/seccomp 与 Gradle/Java 环境） | 无法直接链接进 iOS 二进制 | 📖 **仅作 AOT 架构设计参考**（AOT+DVM 思想已由 Husk `tl_aot` 覆盖） |
| `farhaanaliii/dalvikvm` | `be8455e0be67` | GPL-3.0-only | 纯 Rust DEX 字节码解释器（无 Android Framework / NDK / JNI / GLES） | 无 Android GUI/NDK 桥接 | ❌ **推迟/由 Husk 替代**：Husk `husk-tl-dex.c` + `husk-tl-dvm.c` 已内建完整 JNI 与视图框架 |
| `android_translation_layer` | `main` | GPL-3.0-or-later | 面向桌面 Linux（强耦合 glibc、GTK4、Wayland、GStreamer） | 非 Darwin/Metal 原生，依赖链过重 | ❌ **否决**：iOS 端由 Husk `translation-layer-next` 全面替代 |

### 2.1 开源协议兼容性与严格模块裁剪
- **协议兼容矩阵：** Husk 翻译层显式采用 **GPL-2.0-or-later**（兼容 GalNexus 主工程的 `GPL-3.0-or-later` 分发）；`MoltenVK` 为 **Apache-2.0**；`dynarmic` 为 **0BSD**；`ANGLE` 为 **BSD-3-Clause**。上述组件合法共同链接进同一 iOS App 二进制。
- **裁剪边界：** 仅编译 Husk 的 `src/translation-layer/*.c` 与 `src/translation-layer-next/*.c/.m` 中**系统无关的用户态 Android 翻译层**；显式排除 `husk-console-host.c`（PS4）、QEMU、LineageOS 镜像、`rppairing` 及游戏专用外部驱动残留依赖，确保 **Zero OS Image**。
- **`GalCoreABI` 符号隔离：** `GalCoreDroid.xcframework` 开启 `-fvisibility=hidden` 并经 `localize_core_archive` 局部化隐藏全部内部符号，最终对 `libGalCoreABI.a` 仅导出唯一 C99 注册符号 `gal_core_droid_register`（`strong_exported=1, weak_runtime=0`）。

---

## 3. Linux AArch64 → Darwin/XNU 系统调用与 Bionic ABI 转发架构

```mermaid
flowchart TB
  App["Swift: NativeCoreSessionCoordinator (.tier3Android 互斥 Arena)"] --> ABI["GalCoreABI: galnexus.droid"]
  ABI --> Wrap["gal_core_droid.c (C99 vtable · 唯一导出 gal_core_droid_register)"]
  Wrap --> APK["Clean mmap APK (gal_mmap_open_readonly + tl_zip)"]
  Wrap --> Native64["arm64-v8a 零转译路径 (husk-tl-ld / unity / godot / nativeactivity)"]
  Wrap --> DexVM["纯 DEX 零 JIT 兜底 (husk-tl-dex + husk-tl-framework)"]
  Native64 --> Rewrites["加载期指令重写: x18→TSD · inline svc #0→tl_linux_syscall · tpidr_el0 · adrp"]
  Rewrites --> XMem["husk-tl-xmem: JIT-First (32–48MB) / Husk 3.2 AOT dylib / 禁用 JIT 零 MAP_JIT"]
  Native64 --> Bionic["Bionic + NDK HLE (errno/signal/stat 布局转换 + ALooper/AInputQueue/OpenSL/AAudio)"]
  Bionic --> Gfx["EGL/GLES 2.0–3.1 → ANGLE Metal · Vulkan → MoltenVK.xcframework"]
  Bionic --> Audio["OpenSL ES / AAudio / AudioTrack → Float32 PCM 环形拉取缓冲"]
```

### 3.1 关键 ABI 差异解决机制（Husk 实测落地）
1. **Apple ARM64 `x18` 保留寄存器与 16 KiB 页对齐：** iOS 内核保留平台寄存器 `x18` 并采用 16 KiB 物理页，而 Android `arm64-v8a` `.so` 常见 4 KiB 段对齐及 `x18` shadow call stack 访问。`husk-tl-ld.c` 在加载期将 `x18` 读写重写到 TSD 虚拟槽（`tl_vx18_get`/`set`），并将含混合权限的 4 KiB 页切割（carve）为互不重叠的 `R-X` 与 `RW-` 16 KiB 视图（通过 `adrp` 相对位移在 ±2 GiB 内寻址可写副本）。
2. **Linux `svc #0` 到 Darwin/XNU 系统调用转发：** 内联 `svc #0`（如 Linux arm64 `getpid=172`, `gettid=178`, `futex=98`, `clock_gettime=113`, `mmap=222`, `mprotect=226`）在加载期改写并路由至 `tl_linux_syscall()`；`Bionic` 封装层同步转换 Linux 与 Darwin 在 `34` 以上分叉的 `errno`（如 `EAGAIN` `11 ↔ 35`）、信号号、`stat`/`dirent`/`pthread_mutex_t` 结构体尺寸，以及 AAPCS64 与 Apple arm64 栈传参差异（`husk-tl-egl.c` 对 `glBlitFramebuffer`、`glTexSubImage3D`、`glVertexAttribPointer` 等做 ABI 适配）。
3. **JIT-First 满血主路径 + 无感免 JIT 兜底：**
   - 引入 `tl_xmem_set_policy(bool jit_allowed, size_t max_bytes)`：当 `GalJITManager` 启用 JIT 时，按 4GB 机型红线锁定 `32–48MB` 环形/限额上限（并放宽 pre-iOS-26 `grant_self` 最小可分配粒度至 `16MB`；在 iOS Simulator 上通过 `!TARGET_OS_SIMULATOR` 守卫避免误走真机 TXM 分支）。
   - 当 JIT 不可用或用户关闭时，强制拦截一切 `MAP_JIT`/`PROT_EXEC` 分配，优先尝试缓存中的 Husk AOT Mach-O `.dylib`，若为纯 DEX 应用或带 DEX 入口的 APK 则无感切换至独立 C 语言 `husk-tl-dex.c` 字节码解释器 + `husk-tl-framework.c` 渲染运行，**不弹窗阻断、不触发 `SIGBUS`/`EXC_BAD_ACCESS`**。
4. **GPU 与音频宿主集成：**
   - EGL/GLES2–3.1 优先探测嵌入式 ANGLE Metal（支持 `egl_path = NULL` 自动走 `RTLD_DEFAULT`；当 Host 未挂载真实 `CAMetalLayer` 或在无头测试环境中，自动走 Pbuffer + `tl_egl_set_capture_cb` 回读 RGBA8888 帧）。
   - Vulkan 自动探测 `@rpath/MoltenVK.framework/MoltenVK`（修复 `tl_vk_available()` 支持内置 `MoltenVK.xcframework`），并在无 MoltenVK 场景下优雅令 Guest 回退 GLES。
   - `husk-tl-bionic-ndk.c` 增加 `tl_nwindow_set_post_callback` 与无 `SurfaceTexture` 场景的软件 `ANativeWindow_lock`/`unlockAndPost` 支持。
   - `husk-tl-audio.c` 增加 `tl_audio_set_tap(..., pull_only=true)` 与 `tl_opensles_stop_all()`，确保 Guest OpenSL ES / AAudio / AudioTrack 输出直接泵入 `gal_core_audio_callback` 的 Float32 环形缓冲，并在 `teardown` 前安全汇合全部音频线程。

---

## 4. 4GB RAM 防 Jetsam 5 条红线落地

1. **APK 只读 Clean `mmap`：** `ArchiveImportService` 对判定为 Tier 3 的真·安卓 `.apk` 不再全包解压落盘翻倍空间，而是保留 `base.apk`；`GalCoreDroid` 通过 `gal_mmap_open_readonly` 与 Husk `tl_zip_open` 只读 `mmap` 按需缺页读取 `.so`、DEX 与 `assets/`，只读段不计入脏 `phys_footprint`。
2. **Surface 与纹理 ≤2048px 降采样：** `GalCoreDroid` 将默认与客户端 Surface 宽高硬钳制在 `[64, 2048]` 区间。
3. **Tier 1 / Tier 2 / Tier 3 三层严格互斥：** 修复 `NativeCoreSessionCoordinator` 将 `.tier3Android` 独立申请 `memoryManager.acquireArena(.tier3Android)`；切换核心前触发旧 Arena 释放，`teardown` 时顺序执行 `tl_na_stop`/`tl_unity_stop`/`tl_godot_stop` → `tl_opensles_stop_all` → `tl_audio_teardown` → `tl_dvm_drop_app` → `tl_ld_reset_session` → `tl_a32_reset` → `tl_xmem_release()` (`munmap`) → `gal_mmap_close` → `madvise(MADV_FREE)`。
4. **JIT 代码缓存 32–48MB 环/硬上限：** `cfg->jit_code_cache_limit_mb` 默认钳制在 `16..128MB`（4GB 机型传入 `32`–`48MB`），传入 `tl_xmem_set_policy`（8b 中亦将 `dynarmic` 代码缓存锁定在同一预算内）。
5. **动态水位与分级 Entitlements：** `notify_memory_pressure` 响应清理帧缓冲与闲置资源；主程序继续沿用 `project.yml` 免费自签/付费高内存双 Entitlements 切换机制。

---

## 5. 分期交付（Phase 8a → Phase 8b）与验收用例

- **Phase 8a（本次执行）：**
  1. `GalCoreABI` 新增 `GAL_JIT_BACKEND_DROID_ARM_JIT` 与 `gal_core_droid_register`；集成 `Leviidev/Husk`（翻译层）+ `KhronosGroup/MoltenVK` `v1.4.2`。
  2. 产出 `GalCoreDroid.xcframework`（`strong_exported=1, weak_runtime=0`）与 `MoltenVK.xcframework`（`ios-arm64` + `ios-arm64-simulator`，共 **22 个 XCFramework**）。
  3. 完善 `ArchiveImportService` / `NativeCoreSessionCoordinator` / `EngineDetector` / `EngineType` / `GalCoreBridge` / `project.yml`。
  4. `GalNexusUnitTests` 扩展至 **41 项**（含 `testPhase8ATier1APKHijackNeverLaunchesDroidCore`、`testPhase8AReal64BitAndroidNDKAPKRenderTouchAudioAndMemory` 真实 AArch64 ELF64 APK 渲染+触控变色+OpenSL 音频+`<1.3GB` 内存回收、以及 `testPhase8AMoltenVKVulkanAvailabilityAndDEXNonJITFallback`）。
- **Phase 8b（8a CI 全绿后独立推进）：**
  1. **Phase 8b 已实现落地：** 交叉编译并集成 `azahar-emu/dynarmic`（`a46601580d5512d324104f985b5f0209dc980ddc`，`0BSD`，`DYNARMIC_FRONTENDS=A32`，搭配 pinned submodules `mcl` `5fc4beaf3310` / `oaknut` `94c726ce0338` / `robin-map` `054ec5ad6744` / `fmt` `7b273fbb541c` 与 `Boost 1.87.0` `BSL-1.0` 头文件）至 `GalCoreDroid.xcframework`（通过 `ld -r` 符号局部化保持单一导出符号 `_gal_core_droid_register`）。
  2. 通过 `patch-dynarmic-ios.py` (`oaknut::CodeBlock` 3 模 Apple `MapJIT`/`DualView`/`Mprotect` 动态切换 + `dlsym` 解析 `pthread_jit_write_protect_np` + `CodeGenerator(wptr, ptr)` 双映射修复 + iOS 通用异常后端）与 `gal_dynarmic_bridge.cpp`（32–48MB JIT 缓存上限、`ExclusiveMonitor(1)`、重入安全回退）对接 `husk-tl-arm32.c`。
  3. 对仅含 `armeabi-v7a` 的 32 位独占 APK，JIT-First 主路径启用 `dynarmic` ARM32/Thumb-2/VFP → ARM64 动态重编译（含 `[SVC #0x800000+idx; BX LR]` 导入桩、`[SVC #0x8FFFFF; BX LR]` sentinel 返回、`SVC #0` Linux ARM32 EABI sysno 转发、`ANativeActivity32` 生命周期、`ANativeWindow`/`AInputQueue`/`AAudio` 32 位 NDK 垫片）；无 JIT 或禁用 JIT 时自动跳过 `MAP_JIT` 分配并零崩溃切换 Husk 内置纯 C ARM32/Thumb 解释器兜底，同时在退出时通过 `gal_dynarmic_release()` + `tl_a32_release_memory()` 完整回收 256MB 客户空间与 JIT 代码缓存。
  4. 新增 Phase 8b 验收测试 `testPhase8BDynarmicSelftestAnd4GBCodeCacheCap`、`testPhase8B32BitAPKDetectionAndTier1HijackPriority`、`testPhase8BDynarmicJITAndNonJITFallbackConsistency`（共 **44** 项单测）。
