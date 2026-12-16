import SwiftUI

public struct JITControlCenterView: View {
    @EnvironmentObject private var jitManager: GalJITManager
    @EnvironmentObject private var memoryManager: MemoryBudgetManager

    public init() {}

    public var body: some View {
        NavigationStack {
            List {
                Section("当前运行态与内核安全探测") {
                    HStack {
                        Label("运行模式", systemImage: jitManager.isEffectivelyEnabled ? "bolt.fill" : "shield.checkmark.fill")
                        Spacer()
                        Text(jitManager.badgeText)
                            .font(.subheadline.bold())
                            .foregroundColor(jitManager.isEffectivelyEnabled ? .green : .blue)
                    }

                    diagnosticRow("CS_DEBUGGED (csops)", ok: jitManager.isCSDebugged)
                    diagnosticRow("P_TRACED (调试器挂载)", ok: jitManager.isTraced)
                    diagnosticRow("硬件 W^X 写保护切换", ok: jitManager.wxWriteProtectSupported)

                    HStack {
                        Text("TXM 安全监视器")
                        Spacer()
                        Text(jitManager.txmStatus.displayTitle)
                            .font(.caption.bold())
                            .foregroundColor(jitManager.txmStatus == .detected ? .orange : .secondary)
                    }

                    if !jitManager.diagnosticSummary.isEmpty {
                        Text(jitManager.diagnosticSummary)
                            .font(.caption2.monospaced())
                            .foregroundColor(.secondary)
                    }

                    if let fallbackMsg = jitManager.lastSilentFallbackMessage {
                        Text(fallbackMsg)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    Button {
                        jitManager.refreshStatus(reason: .userRequested)
                        memoryManager.refresh()
                    } label: {
                        Label("安全重新探测 JIT 与内存状态", systemImage: "arrow.clockwise")
                    }
                }

                Section("JIT-First 满血优先与无感兜底") {
                    Picker("全局执行策略", selection: $jitManager.executionPreference) {
                        ForEach(JITExecutionPreference.allCases) { pref in
                            Text(pref.displayName).tag(pref)
                        }
                    }
                    Text("默认以 JIT 作为第一主路径；未挂载 JIT 时静默无感切回 AOT / 高速解释器，零弹窗阻断。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section("4GB RAM 防 Jetsam 红线与互斥竞技场") {
                    HStack {
                        Text("当前活跃内存竞技场")
                        Spacer()
                        Text(memoryManager.activeArena.rawValue)
                            .font(.caption.bold())
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("设备物理内存")
                        Spacer()
                        Text("\(memoryManager.physicalMemoryMB) MB \(memoryManager.isLowRAMDevice ? "(4GB 红线优化档)" : "")")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("当前可用进程内存 (os_proc)")
                        Spacer()
                        Text("\(memoryManager.availableMemoryMB) MB (驱逐红线 <\(memoryManager.lowMemoryEvictThresholdMB) MB)")
                            .font(.subheadline.bold())
                            .foregroundColor(memoryManager.availableMemoryMB < UInt64(memoryManager.lowMemoryEvictThresholdMB) ? .orange : .green)
                    }
                    HStack {
                        Text("JIT 环形代码缓存 (Ring Buffer)")
                        Spacer()
                        Text("推荐 \(jitManager.jitCacheLimitMB) MB / 硬上限 \(jitManager.jitMaxCacheLimitMB) MB")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("CG 纹理缓存硬上限")
                        Spacer()
                        Text("推荐 \(memoryManager.recommendedTextureCacheMB) MB / 硬上限 \(memoryManager.maxTextureCacheMB) MB")
                            .foregroundColor(.secondary)
                    }
                }

                Section("分引擎 & Tier 1/2/3 JIT 加速策略") {
                    strategyRow("阵营 A (Web / Tyrano / RMMV / WebGAL / Web APK)", desc: "直接使用 WKWebView 系统内置 JS JIT，零额外配置。")
                    strategyRow("Lua 引擎 (ONS NSLua / Artemis)", desc: "有 JIT 自动全速启用 LuaJIT Trace；无 JIT 无感切回 ASM 解释器。")
                    strategyRow("Ruby 引擎 (mkxp-z)", desc: "有 JIT 自动激活 YJIT；无 JIT 无感回退 Ruby MRI 解释器。")
                    strategyRow("Python 引擎 (Ren'Py 8)", desc: "有 JIT 时激活 CPython 3.13+ JIT；无 JIT 回退标准 CPython。")
                    strategyRow("WAMR 解密沙盒", desc: "有 JIT 切换 Fast-JIT；无 JIT 自动回退解释模式。")
                    strategyRow("Tier 2 Win32 / Tier 3 Android (Phase 7–8)", desc: "x86/x86_64、ARM32 (dynarmic) 与 ART/DEX JIT 满血加速，无 JIT 走 AOT/解释兜底。")
                }

                Section("侧载挂载说明") {
                    Text("在侧载环境下搭配 StikDebug / SideStore 挂载调试器后，GalNexus 将自动以满血 JIT 主路径运行；若当前为 TXM 硬件监视器设备，由外部调试器完成 RX 页授权。未挂载时自动无感降级保证可玩。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("JIT 与性能中心")
        }
    }

    private func diagnosticRow(_ title: String, ok: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: ok ? "checkmark.circle.fill" : "minus.circle")
                .foregroundColor(ok ? .green : .secondary)
        }
    }

    private func strategyRow(_ title: String, desc: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.subheadline.bold())
            Text(desc)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
    }
}
