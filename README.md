# GalNexus v1.3.0 — iOS 全能多引擎 Galgame 运行器

GalNexus 是一款专为 **iOS 16+**（深度优化 **4GB RAM 机型**与侧载环境）打造的高性能、核心隔离型多引擎视觉小说与轻量化兼容运行器。全项目基于 `project.yml` + `XcodeGen` 与双阶段 GitHub Actions CI 自动构建，共集成 **17 个独立原生 `.xcframework` 核心 + 阵营 A HTML5/Web 全家桶**（合计 22 个预编译 XCFramework）。

## 核心特性
- **iOS 27.3 液态玻璃原生设计系统（v1.3.0）：** 基于 Apple 原生 `.glassEffect()` 与 `GlassEffectContainer`（兼容 iOS 16–25 `.ultraThinMaterial` 镜面高光与减弱透明度降级），彻底去除霓虹/AI 渐变堆叠；恢复系统原生悬浮液态玻璃 TabBar，新增 **浅色琉璃 / 深色暗夜 / 跟随系统** 外观切换与 5 套低饱和自然光学主题（樱绯 / 晴岚 / 暖柿 / 霜钛 / 若竹），并完成 SF Pro 排版体系升级。
- **深度体验、游戏库与性能/Bug 修复（v1.3.0）：** 本地 HTTP 服务新增 **`ETag` / `304 Not Modified`**（严格 RFC 9110）、静态媒体 1 小时私有缓存、`256 KiB` 流式分片与完整 NW.js `fs`；补全 Web Audio `GainNode` 主音量联动及 `WKUIDelegate` `alert`/`confirm`/`prompt` 原生弹窗；修复立绘缓存长 URL 超 APFS 255B 溢出、存储面板缓存路径错误、切后台 `dt` 帧时间尖峰、跨游戏对白串台与 JS 桥重复读盘；扩展 Ren'Py / KiriKiri / WebGAL / RPG Maker / ONS 本地封面识别；游戏库新增继续游玩焦点卡、收藏筛选、多维排序、游玩时长统计、自定义封面、标签与攻略笔记、全局默认配置继承与存储空间管理/备份面板；新增防自动息屏、夜间超暗压暗蒙版、悬浮一键宏栏、左右手镜像、单手竖屏预设及 `.bak` 撤销覆盖。
- **高阶模拟器工具与性能/兼容性增强（v1.2.0）：** 新增**自定义分辨率**（预设 `480p`–`1080p`、`4:3` 经典及自定义 `320–2048px` 偶数对齐防爆内存）、**渲染缩放倍率** (`0.5x–1.5x`)、**Metal 单 Pass 缩放与调色管线**（双线性平滑 / 像素点对点 / **AMD CAS 智能锐化** + 亮度/对比度/饱和度/Gamma 实时调节）、**帧率上限** (`30 / 60 / 120 FPS`) 与**静止帧智能省电**（跳过重复 GPU 提交）；升级音频引擎（主音量/静音/延迟 `5.8–23.2ms`/后台混音 + 来电/AirPods 中断自动恢复）；新增**虚拟鼠标触控板模式**、可收起**虚拟 PC 键盘**（`F1–F12`/`Ctrl`/`Shift`/`Alt` 粘滞/QWERTY）、**外部蓝牙/iPad 实体键盘桥** (`Cmd+S/L/P/K`)、**金手指与工具箱**（RPG Maker MV/MZ 快捷修改、JS 控制台、`localStorage` 在线编辑、原生编码热切换免重启、一键释放缓存、**自定义连招宏**）、**暂停/继续/单帧步进/软重启**、**退出与周期自动存档（独立自动槽）**、**存档槽导入/导出**、**系统离线词典查词与对白 TXT 导出**、**截图相册**与 **3 层嵌套压缩包自动解包**。
- **二次元视觉与图标（v1.1.0）：** 定制星夜樱花二次元少女 App 图标、内置离线樱花星空站台 Hero 横幅插画、三套可切换二次元主题（樱夜星轨 / 蔚蓝学园 / 夕暮物语）、矢量星芒与飘落樱花瓣动态质感背景。
- **全能模拟器控制中心（v1.1.0）：** 支持 **360° 发光模拟摇杆 / 滑指十字键**无缝切换、8 键自定义映射（ABXY / L / R / Start / Select，覆盖键盘键位与模拟器宏动作）、**Turbo 连发**（6–20 Hz）、游玩中**自由拖拽排版**（透明度/缩放/摇杆死区/预设一键切换）、**蓝牙实体手柄直连**（PS5 DualSense / Xbox / Switch Pro / MFi，含 LT 快存 / RT 变速）、**Slot 0–5 多槽位带缩略图即时存档**（原生 + Web 双打通）、**变速齿轮**（`0.5x–3.0x`）、**画面比例**（等比/铺满/4:3/16:9）、**画质滤镜**（CRT 扫描线 / LCD 掌机格 / 夜间护眼暖光）与 **FPS / 内存性能浮窗**。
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
前往 [**Releases (`v1.3.0`)**](https://github.com/guozichaolh/GalNexus/releases/tag/v1.3.0) 下载未签名 `.ipa` 及 `.sha256` 校验文件：

| 安装包 | Entitlements | 适用签名方式 |
| --- | --- | --- |
| `GalNexus-v1.3.0-FreeSideload-unsigned.ipa` | 标准侧载（不含 `increased-memory-limit`） | SideStore / AltStore / 免费 Apple ID / LiveContainer |
| `GalNexus-v1.3.0-PaidHighMem-unsigned.ipa` | 启用 `com.apple.developer.kernel.increased-memory-limit` | 付费开发者证书 / TrollStore / 巨魔或企业签 |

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
