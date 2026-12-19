import SwiftUI

public struct JITControlCenterView: View {
    @EnvironmentObject private var jitManager: GalJITManager
    @EnvironmentObject private var memoryManager: MemoryBudgetManager
    @EnvironmentObject private var coreBridge: GalCoreBridge
    @EnvironmentObject private var artworkService: AnimeArtworkService
    @EnvironmentObject private var themeManager: AnimeThemeManager
    @EnvironmentObject private var controllerManager: PhysicalControllerManager
    @EnvironmentObject private var library: GameLibraryStore
    @EnvironmentObject private var keyboardBridge: HardwareKeyboardBridge
    @State private var showGallerySheet = false
    @State private var showStorageSheet = false
    @State private var syncNote: String?

    public init() {}

    public var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView(preset: themeManager.preset)

                ScrollView {
                    VStack(spacing: 16) {
                        jitStatusCard
                        controllerAndThemeCard
                        memoryGaugeCard
                        animeArtSettingsCard
                        strategyOverviewCard
                    }
                    .padding(16)
                }
            }
            .navigationTitle("模拟与二次元设定")
            .sheet(isPresented: $showGallerySheet) {
                ScreenshotGalleryView()
            }
            .sheet(isPresented: $showStorageSheet) {
                StorageManagerSheet()
            }
        }
    }

    private var jitStatusCard: some View {
        AnimeGlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("JIT-First 运行态探测", systemImage: jitManager.isEffectivelyEnabled ? "bolt.fill" : "shield.checkmark.fill")
                        .font(AnimeFont.sectionTitle)
                        .foregroundColor(AnimeColors.sakuraPink)
                    Spacer()
                    AnimePillBadge(
                        jitManager.badgeText,
                        tint: jitManager.isEffectivelyEnabled ? AnimeColors.mintEmerald : AnimeColors.skyCyan
                    )
                }

                diagnosticRow("CS_DEBUGGED (csops)", ok: jitManager.isCSDebugged)
                diagnosticRow("P_TRACED (调试器挂载)", ok: jitManager.isTraced)
                diagnosticRow("硬件 W^X 写保护切换", ok: jitManager.wxWriteProtectSupported)

                HStack {
                    Text("TXM 安全监视器")
                        .font(AnimeFont.body)
                        .foregroundColor(AnimeColors.textPrimary)
                    Spacer()
                    Text(jitManager.txmStatus.displayTitle)
                        .font(AnimeFont.badge)
                        .foregroundColor(jitManager.txmStatus == .detected ? AnimeColors.amberStar : AnimeColors.textSecondary)
                }

                Picker("全局 JIT 执行策略", selection: $jitManager.executionPreference) {
                    ForEach(JITExecutionPreference.allCases) { pref in
                        Text(pref.displayName).tag(pref)
                    }
                }
                .pickerStyle(.segmented)

                Text("默认以满血 JIT 为主路径；未挂载 JIT 时静默切回 AOT / 高速解释器，绝不弹窗阻断。")
                    .font(AnimeFont.subheadline)
                    .foregroundColor(AnimeColors.textSecondary)

                if let fallbackMsg = jitManager.lastSilentFallbackMessage {
                    Text(fallbackMsg)
                        .font(AnimeFont.badge)
                        .foregroundColor(AnimeColors.amberStar)
                }

                if !jitManager.diagnosticSummary.isEmpty {
                    Text(jitManager.diagnosticSummary)
                        .font(AnimeFont.mono)
                        .foregroundColor(AnimeColors.textSecondary)
                }

                Button {
                    jitManager.refreshStatus(reason: .userRequested)
                    memoryManager.refresh()
                } label: {
                    Label("重新安全探测 JIT 与内存水位", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AnimePrimaryButtonStyle(colors: [AnimeColors.starlightViolet, AnimeColors.skyCyan]))
            }
        }
    }

    private var controllerAndThemeCard: some View {
        AnimeGlassCard(borderColors: themeManager.preset.cardBorderColors) {
            VStack(alignment: .leading, spacing: 14) {
                Label("二次元主题与实体手柄", systemImage: "gamecontroller.fill")
                    .font(AnimeFont.sectionTitle)
                    .foregroundColor(themeManager.accentPrimary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 98, maximum: 140), spacing: 8)], spacing: 8) {
                    ForEach(AnimeThemePreset.allCases) { preset in
                        let selected = themeManager.preset == preset
                        Button {
                            themeManager.preset = preset
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: preset.iconName)
                                    .font(.system(size: 18, weight: .bold))
                                Text(preset.displayName)
                                    .font(AnimeFont.badge)
                            }
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                selected
                                    ? AnyShapeStyle(LinearGradient(colors: preset.buttonGradient, startPoint: .leading, endPoint: .trailing))
                                    : AnyShapeStyle(AnimeColors.pillSurface),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(selected ? Color.white.opacity(0.6) : preset.accentPrimary.opacity(0.35), lineWidth: 1.1)
                            )
                        }
                    }
                }

                Divider()

                HStack {
                    Text("蓝牙 / MFi 手柄状态")
                        .font(AnimeFont.body)
                        .foregroundColor(AnimeColors.textPrimary)
                    Spacer()
                    AnimePillBadge(
                        controllerManager.isConnected ? (controllerManager.connectedControllerName ?? "已连接") : "未连接",
                        tint: controllerManager.isConnected ? AnimeColors.mintEmerald : AnimeColors.skyCyan,
                        systemImage: controllerManager.isConnected ? "checkmark.circle.fill" : "dot.radiowaves.left.and.right"
                    )
                }

                HStack {
                    Text("外部蓝牙 / iPad 键盘")
                        .font(AnimeFont.body)
                        .foregroundColor(AnimeColors.textPrimary)
                    Spacer()
                    AnimePillBadge(
                        keyboardBridge.isConnected ? "已连接（Cmd+S/L/P/K）" : "未连接",
                        tint: keyboardBridge.isConnected ? AnimeColors.mintEmerald : AnimeColors.skyCyan,
                        systemImage: "keyboard.fill"
                    )
                }

                Button {
                    showGallerySheet = true
                } label: {
                    Label("打开截图相册（查看 / 分享 CG）", systemImage: "photo.on.rectangle.angled")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AnimePrimaryButtonStyle(colors: [AnimeColors.skyCyan, AnimeColors.starlightViolet]))

                Button {
                    showStorageSheet = true
                } label: {
                    Label("存储空间管理、缓存清理与全库备份", systemImage: "internaldrive.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AnimePrimaryButtonStyle(colors: [AnimeColors.mintEmerald, AnimeColors.skyCyan]))

                Button {
                    let count = library.applyGlobalDefaultProfileToAllGames()
                    syncNote = count > 0
                        ? "已将全局默认配置同步到 \(count) 款游戏"
                        : "请先在任意游戏的模拟器设置中保存全局默认配置"
                } label: {
                    Label("同步全局默认配置至库内全部游戏", systemImage: "bookmark.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(AnimeColors.sakuraPink)
                .font(AnimeFont.bodyBold)

                if let syncNote {
                    Text(syncNote)
                        .font(AnimeFont.badge)
                        .foregroundColor(AnimeColors.mintEmerald)
                }

                Text("支持 PS5 DualSense / Xbox / Switch Pro / MFi；游玩时打开快捷栏「设置 / 工具箱」可调自定义分辨率、CAS 锐化、调色、鼠标触控板、虚拟键盘与金手指宏。")
                    .font(AnimeFont.subheadline)
                    .foregroundColor(AnimeColors.textSecondary)
            }
        }
    }

    private var memoryGaugeCard: some View {
        AnimeGlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("4GB RAM 防 Jetsam 红线", systemImage: "memorychip")
                    .font(AnimeFont.sectionTitle)
                    .foregroundColor(AnimeColors.mintEmerald)

                let ratio = memoryManager.physicalMemoryMB > 0
                    ? min(1.0, Double(memoryManager.availableMemoryMB) / Double(memoryManager.physicalMemoryMB))
                    : 0.5
                ProgressView(value: ratio)
                    .tint(memoryManager.availableMemoryMB < UInt64(memoryManager.lowMemoryEvictThresholdMB) ? AnimeColors.amberStar : AnimeColors.mintEmerald)

                telemetryRow("活跃内存竞技场", value: memoryManager.activeArena.rawValue, highlight: AnimeColors.sakuraPink)
                telemetryRow("设备物理内存", value: "\(memoryManager.physicalMemoryMB) MB \(memoryManager.isLowRAMDevice ? "(4GB 档)" : "")")
                telemetryRow("可用进程内存", value: "\(memoryManager.availableMemoryMB) MB (红线 <\(memoryManager.lowMemoryEvictThresholdMB) MB)", highlight: AnimeColors.mintEmerald)
                telemetryRow("JIT 环形代码缓存", value: "推荐 \(jitManager.jitCacheLimitMB) MB / 上限 \(jitManager.jitMaxCacheLimitMB) MB")
                telemetryRow("CG 纹理缓存上限", value: "推荐 \(memoryManager.recommendedTextureCacheMB) MB / 上限 \(memoryManager.maxTextureCacheMB) MB")
            }
        }
    }

    private var animeArtSettingsCard: some View {
        AnimeGlassCard {
            VStack(alignment: .leading, spacing: 14) {
                Label("二次元 API 立绘与壁纸", systemImage: "sparkles")
                    .font(AnimeFont.sectionTitle)
                    .foregroundColor(AnimeColors.sakuraPink)

                Toggle(isOn: $artworkService.isEnabled) {
                    Text("启用二次元立绘背景与自动补全封面")
                        .font(AnimeFont.bodyBold)
                        .foregroundColor(AnimeColors.textPrimary)
                }
                .tint(AnimeColors.sakuraPink)

                HStack {
                    Text("图源 API")
                        .font(AnimeFont.body)
                        .foregroundColor(AnimeColors.textPrimary)
                    Spacer()
                    Picker("图源 API", selection: $artworkService.selectedProvider) {
                        ForEach(AnimeArtProvider.allCases) { prov in
                            Text(prov.displayName).tag(prov)
                        }
                    }
                    .tint(AnimeColors.skyCyan)
                }

                telemetryRow("缓存占用（上限 40 MB）", value: ByteCountFormatter.string(fromByteCount: artworkService.cacheSizeBytes, countStyle: .file))
                Text(artworkService.lastStatusNote)
                    .font(AnimeFont.subheadline)
                    .foregroundColor(AnimeColors.textSecondary)

                HStack(spacing: 12) {
                    Button {
                        Task { await artworkService.refreshHeroArtwork() }
                    } label: {
                        Label("换一张立绘", systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AnimePrimaryButtonStyle())

                    Button {
                        artworkService.clearCache()
                    } label: {
                        Label("清空缓存", systemImage: "trash")
                            .font(AnimeFont.bodyBold)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.bordered)
                    .tint(AnimeColors.amberStar)
                }
            }
        }
    }

    private var strategyOverviewCard: some View {
        AnimeGlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("全引擎 JIT 分流矩阵", systemImage: "cpu.fill")
                    .font(AnimeFont.sectionTitle)
                    .foregroundColor(AnimeColors.starlightViolet)

                strategyItem("阵营 A · HTML5 / Web", detail: "直连 WKWebView 原生 JS JIT + 本地 HTTP Range + Tyranor 级 NW.js fs/path 垫片。")
                strategyItem("阵营 B · 开源主流核心", detail: "ONScripter（LuaJIT / ASM）、VNDS、KiriKiri2/Z（WAMR + XP3 插件）、Ren'Py 8（CPython 3.12 + Py2 兼容）。")
                strategyItem("阵营 C / D · 经典厂牌与 RPG", detail: "RealLive、AVG32、AliceSoft System 3/4、EasyRPG 2000/2003、mkxp-z（Ruby MRI / 可选 YJIT）。")
                strategyItem("阵营 E · 商业逆向核心", detail: "Artemis（LuaJIT）、CatSystem2、BGI / Ethornell、SiglusEngine、YU-RIS 独立隔离核心。")
                strategyItem("Tier 2 Win32 / Tier 3 Android", detail: "retrowin32（PE/DLL 微转译）；GalCoreDroid（ARM64 直跑 + Dynarmic ARM32→ARM64 JIT + Husk 纯 C 兜底）。")
                strategyItem("外部 JIT 挂载提示", detail: "使用 SideStore / AltStore + StikDebug 或调试器挂载后，切回前台会自动探测并热切换；未挂载时零崩溃静默兜底。")

                Divider()

                DisclosureGroup("查看已注册原生核心 (\(coreBridge.registeredCores.count))") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(coreBridge.registeredCores) { core in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(core.displayName)
                                    .font(AnimeFont.bodyBold)
                                    .foregroundColor(AnimeColors.textPrimary)
                                Spacer()
                                Text("v\(core.version) · \(core.licenseSPDX)")
                                    .font(AnimeFont.badge)
                                    .foregroundColor(AnimeColors.skyCyan)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
                .font(AnimeFont.bodyBold)
                .foregroundColor(AnimeColors.sakuraPink)
            }
        }
    }

    private func diagnosticRow(_ title: String, ok: Bool) -> some View {
        HStack {
            Text(title)
                .font(AnimeFont.body)
                .foregroundColor(AnimeColors.textPrimary)
            Spacer()
            Image(systemName: ok ? "checkmark.circle.fill" : "minus.circle.fill")
                .font(.system(size: 20))
                .foregroundColor(ok ? AnimeColors.mintEmerald : AnimeColors.textSecondary)
        }
    }

    private func telemetryRow(_ title: String, value: String, highlight: Color = AnimeColors.textSecondary) -> some View {
        HStack {
            Text(title)
                .font(AnimeFont.body)
                .foregroundColor(AnimeColors.textPrimary)
            Spacer()
            Text(value)
                .font(AnimeFont.badge)
                .foregroundColor(highlight)
        }
    }

    private func strategyItem(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(AnimeFont.bodyBold)
                .foregroundColor(AnimeColors.textPrimary)
            Text(detail)
                .font(AnimeFont.subheadline)
                .foregroundColor(AnimeColors.textSecondary)
        }
    }
}
