# GalNexus — iOS 全能多引擎 Galgame 运行器

GalNexus 是一款专为 iOS 16+（重点优化 4GB RAM 机型与侧载环境）设计的高性能、核心隔离型多引擎视觉小说运行器，通过 GitHub Actions 全自动构建未签名 `.ipa`。

## 核心设计亮点
- **类 RetroArch 的纯 C99 统一核心接口 (`GalCoreABI`)：** 严禁任何手写残缺玩具解释器；各原生引擎核心以 `-fvisibility=hidden` 隔离为独立 `.xcframework`，公共底层库统一集中编译，杜绝重复符号冲突。
- **JIT-First 满血优先 + 无感兜底 (`GalJITManager`)：** 侧载环境下默认以 JIT 开启作为性能与兼容性的第一主路径；支持 StikDebug/TXM 与 W^X 安全探测，未挂载 JIT 时静默无感切回 AOT/解释器兜底，零弹窗阻断、零闪退，仅以极简 `⚡ JIT` / `标准` 角标区分。
- **三级去系统兼容架构 + 4GB RAM 防 Jetsam 红线：** 支持 APK/XAPK Tier 1 流式拆包劫持直通原生核心；全阶段贯彻 Clean 只读 `mmap`、Tier 1/2/3 互斥内存竞技场、32–48MB JIT 环形代码缓存、250MB 激进纹理驱逐与 `FreeSideload` / `PaidSign` 分级 Entitlements。
- **阵营 A（Phase 1）开箱即用：** 内置 `127.0.0.1` 流式 `Range` HTTP 服务器 + 深度定制 `WKWebView` 桥接，完整支持 TyranoScript、RPG Maker MV/MZ、WebGAL、Monogatari、Twine、Light.vn (Web)、Construct HTML5 及 Web 套壳 APK，提供 `localStorage` / `IndexedDB` 沙盒持久化防丢失、自动音频解锁、全手势触控映射、RPG 虚拟按键板、自定义字体注入与对白文本 Hook。
- **零拷贝导包与流式传包：** 支持 iOS「文件」App 安全作用域书签原地读取、基于 `libarchive` + `uchardet` 的流式 ZIP/RAR/7z/APK 解压（自动修正 Shift-JIS/GBK 文件名乱码），以及局域网 HTTP 网页上传 + WebDAV 挂载。

## 仓库结构
- [`docs/RFC-Architecture.md`](docs/RFC-Architecture.md) — 完整技术架构规格书（含 5 阵营上游仓库选型、GPL/MIT 隔离方案、C99 ABI、TXM JIT 检测与 CI 设计）
- [`COMPATIBILITY.md`](COMPATIBILITY.md) — 各阶段引擎实测与兼容矩阵
- [`deps/deps-manifest.json`](deps/deps-manifest.json) — 上游依赖与引擎仓库精确版本清单
- `CoreABI/` — 纯 C99 `GalCoreABI` 头文件、核心注册表、安全 JIT 探测、内存水位监控、编码检测与流式解包
- `Sources/GalNexus/` — SwiftUI + UIKit iOS 主程序源码
- `Tests/` — XCTest 单元测试与 JS Bridge 本地自动化测试
- `Scripts/` & `.github/workflows/` — XcodeGen (`project.yml`) 与分离式 `build-deps.yml` / `build-ipa.yml` 流水线

## 构建说明
1. **依赖预编译 (`.github/workflows/build-deps.yml`)：** 交叉编译 iOS `arm64`（及 CI 测试用 `iphonesimulator`）依赖为 `.xcframework` 并缓存发布。
2. **主程序构建 (`.github/workflows/build-ipa.yml`)：** 拉取预编译包 → `xcodegen generate --spec project.yml` → 运行单元测试 → 构建 Release `iphoneos` → 产出未签名 `.ipa`。
