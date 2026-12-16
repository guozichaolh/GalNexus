import SwiftUI

public struct JITControlCenterView: View {
    @EnvironmentObject private var jitManager: GalJITManager
    @EnvironmentObject private var memoryManager: MemoryBudgetManager
    @EnvironmentObject private var artworkService: AnimeArtworkService

    public init() {}

    public var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView()

                ScrollView {
                    VStack(spacing: 16) {
                        jitStatusCard
                        memoryGaugeCard
                        animeArtSettingsCard
                        strategyOverviewCard
                    }
                    .padding(16)
                }
            }
            .navigationTitle("性能与二次元设定")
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

                strategyItem("阵营 A · Web / Web APK", detail: "直连 WKWebView 原生 JS JIT + Tyranor 级 NW.js fs/path 垫片。")
                strategyItem("阵营 B.1 · ONScripter-Yuri / VNDS", detail: "Phase 2 原生直跑！NSLua 有 JIT 自动开 LuaJIT Trace，无 JIT 切 ASM 解释器。")
                strategyItem("WAMR / Ren'Py / mkxp-z", detail: "后续阶段自动切换 WAMR、YJIT 与 CPython JIT，无 JIT 零崩溃回退。")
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
