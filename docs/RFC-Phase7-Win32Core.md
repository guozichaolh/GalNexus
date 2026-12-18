# RFC — Phase 7: Tier 2 无系统 Windows 兼容层 `GalWin32Core`

> 状态：**草案 / 待确认**（2026-12-18）  
> 前置：Phase 1–6 全部 CI 跑绿（`origin/main` @ `321f200`，19 XCFrameworks，`GalNexusUnitTests` 32/32）。  
> 本文件只做**上游基座与协议审计 + 架构决策**，不包含任何 Phase 8（`GalDroidCore`）内容。

---

## 1. 目标与验收标准（摘自 SPEC）

| 项 | SPEC 要求 |
|---|---|
| 定位 | 未命中 Tier 1 的闭源 2D/轻 3D PC 独占作；复用为 KiriKiri 冷门闭源 `.dll` 插件执行桥 |
| 内存 | 基础开销 200–500MB；验收峰值 `< 1.2GB`；退出后 Arena 回落 `< 80MB` |
| CPU | x86 / x86_64 → ARM64 **JIT 主路径** + 解释器兜底（无 JIT 零崩溃） |
| HLE | `kernel32` / `user32` / `advapi32`(虚拟注册表/INI) / `gdi32` / `ddraw`→Metal / `d3d8`·`d3d9`→ANGLE / `dsound`·`winmm`→CoreAudio / `ole32`·`shell32`·`msvcrt` |
| 转区 | 内置 Locale Emulator：CP932 / CP936 / CP950 |
| 媒体 | `DirectShow` / `MCI` / `VFW` / `XAudio2` 高阶截获 → 共享 FFmpeg / AVFoundation |
| 验收 | 真实 Shift-JIS 32 位 Win32 VN PE32 Demo：渲染、发声、对白 Hook、`< 1.2GB`、完整回收 |

---

## 2. 上游候选审计（只读 GitHub API 实测，2026-12-18）

| 候选 | 固定版本 | 协议 | CPU 能力 | Win32 HLE | iOS 适配 | 结论 |
|---|---|---|---|---|---|---|
| `unicorn-engine/unicorn` | `7c5db94191defc1e04a4f66f4eb1220903cba837`（Release `2.1.4`） | **GPL-2.0（仅 v2，`COPYING` = GPLv2，README “Distributed under GPLv2”）** | QEMU 5 TCG，x86 16/32/64 → AArch64 JIT | 无 | `alloc_code_gen_buffer` 走 `USE_MAP_JIT` + `HAVE_PTHREAD_JIT_PROTECT`（macOS arm64 路径）；`qemu/tcg/` 下仅 `aarch64,arm,i386,loongarch64,mips,ppc,riscv,s390,sparc`，**无 TCI 解释器** → 无 JIT 时无法运行；无 QEMU ≥6 的 split-W^X | ❌ **否决**：① GPL-2.0-only 与已链接的 GPL-3.0-or-later 核心（EasyRPG Player、`yuris-kernel`）不兼容；② 无解释器兜底；③ retrowin32 的 `x86-unicorn` 后端 `block()`/`unblock()` 仍为 `todo!()`，违反 Zero-Stub |
| `jart/blink` | `3d3a07397852136ed24ca39e2b88838f7a2ca979`（Release `1.1.0`） | **ISC** | x86-64 解释器 + ARM64 “线程化 JIT”；`XED_MODE_LEGACY`（32 位保护模式）存在于 metal 模式；`DisableJit()` 运行时切换到同核 `JitlessDispatch` 解释路径 | 无（Linux syscall 仿真） | JIT 区为静态 `g_code[kJitMemorySize]`，**`kJitMemorySize = 32,505,856` 字节（≈31MB，天然满足 32–48MB 环形红线）**；Apple arm64 分支用 `msr S3_4_c15_c2_7` / `S3_6_c15_c1_5` 直写 APRR 寄存器（iOS 用户态特权指令，必须补丁剔除）；另有非 RWX 系统的 “staging + `mprotect(RX)`” 路径（OpenBSD 式），可对接 `CS_DEBUGGED` | ✅ **JIT 主路径首选（7B）**：协议兼容、JIT/解释同核、缓存上限合规；缺口是无 PE/Win32，需要写 retrowin32 的 Blink CPU 后端 |
| `ptitSeb/box64` | `860de4ad24be101b1870a272bca6b0bb662d15bb`（Release `v0.4.4`） | MIT | x86_64 → ARM64 Dynarec | 无（依赖 Wine） | `OS_LINUX_SRC` / ELF loader / Linux 信号 / `wrappedldlinux`；CMake 在非 Linux 目标强制关闭 `BOX32` | ❌ 否决：Linux ELF 宿主强耦合；`box86` 需 ARM32 宿主 |
| `evmar/retrowin32` | `7c9243072755da54054bcaa9e1351371af638ded`（2026-05-11） | **Apache-2.0** | `x86` crate：自研 x86-32 解释器（`iced-x86` 解码 + `icache.rs` 解码缓存 + `fpu.rs`）；另有 `x86-64`（macOS x86-64/Rosetta LDT，iOS 不可用）与 `x86-unicorn`（不完整） | **有**：`pe` 加载器 + `kernel32`(file/ini/nls/thread/sync/resource) / `user32`(window/message/dialog/menu/timer/paint) / `gdi32`(dc/bitmap/text/palette/draw) / `ddraw` / `dsound` / `winmm`(wave/mci/midi/mixer/time) / `advapi32` / `ole32` / `oleaut32` / `comctl32` / `dinput` / `ucrtbase` / `vcruntime140` / `shlwapi` / `version` / `wininet` / `bass` / `ntdll` | 纯 Rust，`aarch64-apple-ios(-sim)` staticlib 可直接交叉编译（与 Phase 5A/6B Rust 核心同一流水线）；宿主抽象 `win32_system::host`（`Surface::write_pixels` RGBA32 / `bit_blt`、`Window`、`Audio::write/pos`、`FileSystem`）可直接对接 `GalCoreABI` | ✅ **Win32 HLE + 解释器兜底基座（7A）**。风险：上游 README 已声明“abandoned in favor of Theseus”“Likely will fail if given a program I haven't worked on yet”；`nls.rs` 中 `IsValidCodePage` 仅认 `1252` → 转区需 GalNexus 自维护补丁 |
| `evmar/theseus` | `33ca29dc44cb914f7443aa5df90e8081820d1f67` | Apache-2.0 | DOS/Win32 **静态翻译器**（逐个 exe 宿主侧离线编译） | — | 运行时导入游戏需要设备端编译 + 签名，iOS 不可行 | ❌ 否决（运行时路径）；可作为未来离线工具链备忘 |

### 2.1 协议隔离结论
- 选型 retrowin32（Apache-2.0）+ Blink（ISC）+ `iced-x86`（MIT）+ `encoding_rs`（Apache-2.0 OR MIT），与现有 GPL-3.0-or-later / LGPL / MPL 组件全部兼容。
- 明确**不引入** Unicorn（GPL-2.0-only）、QEMU 整体（GPL-2.0-only 部分文件）。

---

## 3. 架构决策

```mermaid
flowchart LR
  App["Swift: NativeCoreSessionCoordinator (.tier2Win32 Arena)"] --> ABI["GalCoreABI: galnexus.win32"]
  ABI --> Wrap["gal_core_win32.c (C99 vtable)"]
  Wrap --> Rust["galwin32 Rust staticlib"]
  Rust --> HLE["retrowin32 win32 + builtin DLLs"]
  Rust --> Host["GalNexus Host: RGBA framebuffer / PCM ring / sandbox FS / LocaleEmu / TextHook"]
  HLE --> CPUi["x86-emu 解释器 (7A, 永远可用)"]
  HLE --> CPUj["Blink ARM64 JIT 后端 (7B, JIT 可用时)"]
```

### 3.1 分批交付（建议）
- **7A — 可运行底座（无 JIT 亦可玩）**
  - `Cores/GalCoreWin32/`：Rust crate 依赖 retrowin32（固定 commit，`x86-emu` feature），实现 `win32_system::host::Host`：
    - `Surface` → 每个窗口/主表面的 RGBA8888 帧缓冲，`get_video_surface` 输出最近一次 `show()`/`BitBlt` 的主表面；
    - `Audio` → 无锁 PCM 环形缓冲，`audio_callback` 拉取（转 float32 interleaved）；
    - `FileSystem` → 游戏根目录映射为 `C:\`，写操作重定向到 `save_dir_path` 覆盖层；
    - `Message` → `send_input` 的指针/按键事件转换为 `WM_LBUTTONDOWN` 等。
  - **Locale Emulator 补丁**（`Scripts/patch-retrowin32-ios.py`，幂等）：`GetACP`/`GetOEMCP` 返回游戏锁定的代码页，`IsValidCodePage` / `MultiByteToWideChar` / `WideCharToMultiByte` / `IsDBCSLeadByte(Ex)` 用 `encoding_rs` 实现 CP932/CP936/CP950，`*A` 系列路径与窗口标题统一经此转换。
  - **对白 Hook**：在 `gdi32` `TextOutA/W`、`ExtTextOutA/W`、`DrawTextA/W` 处回调 `text_hook_cb`（按代码页转 UTF-8）。
  - **Clean mmap**：PE 文件经 `gal_mmap_open_readonly` 只读映射解析；节区需拷入可写的客体地址空间（客体内存语义要求），实现时核实 `memory` crate 的 `mem-box` 分配方式，若为整块堆分配则改为 `mmap(MAP_ANON)` 惰性提交保留区以避免 4GB 全量计入 `phys_footprint`。
  - ABI：`core_id = galnexus.win32`，`engine_id = GAL_ENGINE_WINDOWS_PE`，`supported_jit_backend = GAL_JIT_BACKEND_EXPERIMENTAL_X86`，唯一导出 `gal_core_win32_register`；Swift 侧 `.windowsPE` 走 `.tier2Win32` 互斥竞技场。
- **7B — JIT 主路径**
  - 为 retrowin32 新增 `machine_blink.rs` 后端（C FFI 链接 Blink 静态库），32 位 `XED_MODE_LEGACY` + 平坦段 + `FS` 指向 TEB；客体页通过 Blink 页表 `PAGE_HOST` 指向同一块客体内存。
  - Blink iOS 补丁：剔除 APRR `msr` 直写；JIT 可用时走 `MAP_JIT` + 运行时 `dlsym("pthread_jit_write_protect_np")`（与 `gal_jit_probe` 现有探测一致），否则走 staging + `mprotect(RX)`；JIT 不可用 / 失败一律 `DisableJit()` → 同核解释执行，零弹窗。
  - JIT 区即 `kJitMemorySize ≈ 31MB`，满足 32–48MB 环形红线（满后 `ForceJitBlocksToRetire` 回收老块）。
- **7C — SPEC 剩余高阶项（单独评审）**
  - `d3d8`/`d3d9` → ANGLE、`DirectShow`/`VFW`/`XAudio2` 截获、x86_64 PE32+、KiriKiri `.dll` V2Link 桥。**retrowin32 不含 d3d8/d3d9 与 DirectShow**，均为从零的大型 HLE 工作，需在 7A/7B 跑绿后单独出 RFC。

### 3.2 与 SPEC 的差距（如实记录）
| SPEC 项 | 本 RFC 覆盖 | 说明 |
|---|---|---|
| x86 解释兜底 | 7A ✅ | retrowin32 `x86-emu` |
| x86 JIT 主路径 | 7B ✅（计划） | Blink 后端需自研集成，无现成上游方案 |
| x86_64 PE32+ | 7C | retrowin32 仅 32 位 |
| kernel32/user32/gdi32/ddraw/dsound/winmm/advapi32/ole32 | 7A ✅ | 上游已有，覆盖度有限 |
| shell32 / msvcrt | 7A 部分 | 上游有 `ucrtbase`/`vcruntime140`，无 `shell32`/`msvcrt` 独立 crate，按需补 |
| d3d8/d3d9 → ANGLE | 7C | 上游无 |
| DirectShow/VFW/XAudio2 | 7C | 上游无；`winmm` MCI 可在 7A 接 FFmpeg |
| Locale Emulator CP932/936/950 | 7A ✅ | 补丁实现 |
| KiriKiri `.dll` 桥 | 7C | 依赖 7B 稳定后设计 |
| 真实商业 VN 兼容性 | ⚠️ 低 | 上游自述仅跑过少量程序；验收 Demo 为自生成 Shift-JIS PE32 |

---

## 4. 构建与 CI
- Cargo 双目标 `aarch64-apple-ios` / `aarch64-apple-ios-sim`，`crate-type = ["staticlib"]`，与 Phase 5A/6B Rust 核心共用 `build-deps-ios.sh` 流程 → `localize_core_archive` → `check_exported_symbols`（`strong_exported=1, weak_runtime=0`）→ `GalCoreWin32.xcframework`。
- 纯 Rust 依赖，预计增量构建 < 5 分钟，`Build Precompiled Deps` 总时长保持 < 70 分钟。
- `Scripts/validate_repo.py`：放行 `Cores/GalCoreWin32`，继续拦截 `twoyi` / `dynarmic` / `MoltenVK`（Phase 8）。

## 5. 测试计划
1. 注册与 16 核零泄漏切换（扩展 `testMultiEngineFiveSwitchZeroLeak`）。
2. `Scripts/gen-win32-test-pe.py` 生成真实 PE32（x86 机器码 + 导入表：`kernel32`/`user32`/`gdi32`/`winmm`），在解释器上执行：`CreateWindowExA`（Shift-JIS 标题）→ `TextOutA`（Shift-JIS 对白）→ `BitBlt` → `waveOutWrite` → `ExitProcess`；断言帧缓冲非空像素、UTF-8 对白 Hook、音频样本非零、`phys_footprint < 1.2GB`、teardown 后回落。
3. 7B 追加：同一 PE 在 Simulator（宿主可 JIT）下 JIT 路径与解释路径寄存器/输出一致性对比。

## 6. 风险
- retrowin32 上游已停止维护 → GalNexus 以补丁脚本固定版本自维护。
- 真实商业 Galgame（DirectShow 片头、D3D 特效、注册表校验）在 7A/7B 阶段大概率无法完整运行；用户可见状态标签应标注“实验性”。
- Blink 32 位保护模式路径主要服务于 metal/BIOS 场景，用户态 Win32 负载下的正确性需逐指令对比测试（与 `x86-emu` 交叉校验）。
