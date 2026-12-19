# GalNexus v1.0.0 — iOS 全能多引擎 Galgame 运行器

GalNexus 是一款专为 **iOS 16+**（深度优化 **4GB RAM 机型**与侧载环境）打造的高性能、核心隔离型多引擎视觉小说与轻量化兼容运行器。全项目基于 `project.yml` + `XcodeGen` 与双阶段 GitHub Actions CI 自动构建，共集成 **17 个独立原生 `.xcframework` 核心 + 阵营 A HTML5/Web 全家桶**（合计 22 个预编译 XCFramework）。

## 核心特性
- **类 RetroArch 的纯 C99 核心隔离 (`GalCoreABI`)：** 严禁任何手写残缺玩具解释器；每个引擎均基于成熟开源核心编译（`-fvisibility=hidden` + `ld -r` 符号局部化），仅导出 1 个注册符号 `gal_core_*_register`，公共底层库统一在 `GalSharedDeps.xcframework` 中共享。
- **JIT-First 满血优先 + 无感免 JIT 兜底 (`GalJITManager`)：** 通过 `csops` / `P_TRACED` / TXM 安全探测运行态，切回前台自动向活跃核心推送最新 JIT 状态；未挂载外部 JIT 时静默切换 AOT / 高速解释器路径，零 `MAP_JIT` 崩溃、零弹窗阻断。
- **4GB RAM 防 Jetsam 红线：** 大型封包 / APK 只读 Clean `mmap`、Wi-Fi 网页上传与 WebDAV 64 KiB 全程流式落盘与下载（常驻内存 < 2 MB）、纹理 <= 2048px、Tier 1/2/3 三层互斥内存竞技场、JIT 代码缓存硬上限 32–48 MB。
- **开箱即用中日文显示：** 内置 Apache-2.0 授权 `DroidSansFallbackFull.ttf`（`GalNexusFallbackCJK.ttf`，自动落盘至 `Fonts/default.ttf`），结合 `uchardet` + 启发式编码识别（Shift-JIS / CP932 / GB18030 / Big5 / EUC-JP / UTF-8），支持导入自定义 `.ttf/.otf/.ttc` 并配置 Windows 字体映射。
- **完整游玩体验：** 支持 iOS「文件」App 原地零拷贝挂载、`.zip/.rar/.7z/.apk/.xapk` 流式解压与系统「用 GalNexus 打开」、WebDAV 整文件夹接收导入、双指/三指/长按手势映射、虚拟方向键、快存/快读（Slot 0）、真实画面 PNG 截图与对白文本 Hook 履历。

## 全阵营引擎支持矩阵（详见 [`COMPATIBILITY.md`](COMPATIBILITY.md)）
| 阵营 | 核心 / 引擎 |
| --- | --- |
| **阵营 A · Web / HTML5** | TyranoScript、RPG Maker MV/MZ（含 NW.js `fs`/`path` 垫片）、WebGAL、Monogatari、Twine、Light.vn (Web)、Construct HTML5 |
| **阵营 B · 开源主流核心** | ONScripter / Yuri / Ponscripter（LuaJIT / ASM）、VNDS、KiriKiri2 / KiriKiriZ（`krkrsdl2` + WAMR / XP3 插件）、Ren'Py 8（CPython 3.12 + Py2 兼容） |
| **阵营 C · 日系经典厂牌** | RealLive、AVG32、AliceSoft System 3.x（`xsystem35-sdl2`）、AliceSoft System 4.x（`xsystem4`） |
| **阵营 D · 同人 RPG / ADV** | RPG Maker 2000/2003（`EasyRPG Player`）、RPG Maker XP/VX/VX Ace（`mkxp-z` + Ruby MRI / 可选 YJIT） |
| **阵营 E · 商业逆向核心** | Artemis（LuaJIT）、CatSystem2、BGI / Ethornell、SiglusEngine、YU-RIS |
| **Tier 2 · Win32 实验桥** | `GalCoreWin32`（`retrowin32` PE / DLL 微转译桥，联动 KiriKiri 闭源插件） |
| **Tier 3 · Android 轻量化核心** | `GalCoreDroid`（ARM64 零转译 + Dynarmic ARM32→ARM64 JIT + Husk 纯 C 兜底 + ANGLE Metal + MoltenVK） |

## 侧载安装与双版本说明（GitHub Releases）
前往 [**Releases (`v1.0.0`)**](https://github.com/guozichaolh/GalNexus/releases/tag/v1.0.0) 下载未签名 `.ipa` 及 `.sha256` 校验文件：

| 安装包 | Entitlements | 适用签名方式 |
| --- | --- | --- |
| `GalNexus-v1.0.0-FreeSideload-unsigned.ipa` | 标准侧载（不含 `increased-memory-limit`） | SideStore / AltStore / 免费 Apple ID / LiveContainer |
| `GalNexus-v1.0.0-PaidHighMem-unsigned.ipa` | 启用 `com.apple.developer.kernel.increased-memory-limit` | 付费开发者证书 / TrollStore / 巨魔或企业签 |

- **可选 JIT 加速：** 使用 SideStore / AltStore 侧载后，可配合 **StikDebug** 等工具附加调试器启用 JIT；启动或切回前台时 GalNexus 自动检测并在右上角徽章切换为 `⚡ JIT`。
- **本地传包与截图：** `Info.plist` 已启用 `UIFileSharingEnabled` 与 `LSSupportsOpeningDocumentsInPlace`，可在「文件」App 内直接访问 `GalNexus/Inbox` 与 `GalNexus/Screenshots`，也可开启 App 内局域网 Wi-Fi / WebDAV 传包。

## 仓库结构与构建
- [`docs/RFC-Architecture.md`](docs/RFC-Architecture.md) — 总体技术架构 RFC
- [`COMPATIBILITY.md`](COMPATIBILITY.md) — 各阶段实测 CI 指标与兼容矩阵
- [`deps/deps-manifest.json`](deps/deps-manifest.json) — 全部上游依赖与精确版本清单
- `CoreABI/` — 纯 C99 统一 ABI、安全 JIT 探测、内存水位、编码探测与流式归档
- `Cores/` — 17 个独立引擎核心适配器
- `Resources/Fonts/` — 内置 Apache-2.0 开源 CJK 回退字体与许可证
- `Sources/GalNexus/` — SwiftUI + UIKit iOS 客户端源码
- `Tests/` — XCTest 单元测试与 JS Bridge 自动化测试
- `Scripts/` & `.github/workflows/` — XcodeGen 生成与两阶段预编译/打包 CI

> **法律声明：** GalNexus 仅提供开源运行时与兼容框架，不包含任何受版权保护的游戏资源、密钥或 BIOS；请仅运行您合法拥有的游戏文件。
