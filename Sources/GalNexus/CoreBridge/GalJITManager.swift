import Foundation
import GalCoreABI

public enum JITTXMStatus: String {
    case notDetected
    case detected
    case unknown

    public var displayTitle: String {
        switch self {
        case .notDetected: return "未检测到 TXM"
        case .detected: return "检测到硬件 TXM"
        case .unknown: return "沙盒受限（未知）"
        }
    }
}

public enum JITExecutionPreference: String, CaseIterable, Codable, Identifiable {
    case jitFirst
    case forceStandard

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .jitFirst: return "JIT-First 满血优先（有 JIT 全速，无 JIT 静默兜底）"
        case .forceStandard: return "强制标准模式（AOT / 高速解释器）"
        }
    }
}

public enum GameJITOverride: String, CaseIterable, Codable, Identifiable {
    case inherit
    case preferJIT
    case forceInterpreter

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .inherit: return "跟随全局 (JIT-First)"
        case .preferJIT: return "强制优先 JIT"
        case .forceInterpreter: return "强制标准解释器 / AOT"
        }
    }
}

public enum JITRefreshReason: String {
    case appLaunch
    case foregroundBecameActive
    case userRequested
    case preGameLaunch
}

@MainActor
public final class GalJITManager: ObservableObject {
    @Published public private(set) var isAvailable: Bool = false
    @Published public private(set) var isCSDebugged: Bool = false
    @Published public private(set) var isTraced: Bool = false
    @Published public private(set) var wxWriteProtectSupported: Bool = false
    @Published public private(set) var txmStatus: JITTXMStatus = .notDetected
    @Published public private(set) var txmHandshakeRequired: Bool = false
    @Published public private(set) var diagnosticSummary: String = ""
    @Published public private(set) var lastRefreshReason: JITRefreshReason = .appLaunch
    @Published public private(set) var lastProbeDate: Date = Date()
    @Published public private(set) var jitCacheLimitMB: UInt32 = 32
    @Published public private(set) var jitMaxCacheLimitMB: UInt32 = 48
    @Published public private(set) var jitRingBufferEnabled: Bool = true
    @Published public private(set) var lastSilentFallbackMessage: String?

    @Published public var executionPreference: JITExecutionPreference {
        didSet { UserDefaults.standard.set(executionPreference.rawValue, forKey: Keys.executionPreference) }
    }

    private enum Keys {
        static let executionPreference = "galnexus.jit.execution_preference"
    }

    private var wasAvailableBeforeBackground = false

    public init() {
        let defaults = UserDefaults.standard
        if let rawPref = defaults.string(forKey: Keys.executionPreference),
           let parsed = JITExecutionPreference(rawValue: rawPref) {
            self.executionPreference = parsed
        } else {
            self.executionPreference = .jitFirst
        }
        refreshStatus(reason: .appLaunch)
    }

    public func refreshStatus(reason: JITRefreshReason) {
        var probe = gal_jit_probe_result_t()
        gal_jit_probe(&probe)

        var mem = gal_memory_snapshot_t()
        gal_memory_get_snapshot(&mem)

        let prevAvailable = isAvailable

        isCSDebugged = probe.cs_debugged
        isTraced = probe.p_traced
        wxWriteProtectSupported = probe.wx_write_protect_supported
        txmHandshakeRequired = probe.txm_handshake_required
        isAvailable = probe.jit_available_direct

        switch probe.txm_status {
        case GAL_TXM_DETECTED:
            txmStatus = .detected
        case GAL_TXM_UNKNOWN:
            txmStatus = .unknown
        default:
            txmStatus = .notDetected
        }

        jitCacheLimitMB = mem.recommended_jit_cache_mb
        jitMaxCacheLimitMB = mem.max_jit_cache_mb
        jitRingBufferEnabled = mem.jit_ring_buffer_enabled

        diagnosticSummary = withUnsafePointer(to: probe.diagnostic_summary) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: probe.diagnostic_summary)) {
                String(cString: $0)
            }
        }
        lastRefreshReason = reason
        lastProbeDate = Date()

        if reason == .foregroundBecameActive && (prevAvailable || wasAvailableBeforeBackground) && !isAvailable {
            lastSilentFallbackMessage = "后台切回后 JIT 挂载已失效，已无感切换为标准解释/AOT 兜底。"
        } else if isAvailable {
            lastSilentFallbackMessage = nil
        }
    }

    public func markEnteredBackground() {
        wasAvailableBeforeBackground = isAvailable
    }

    public var globalEnabled: Bool {
        get { executionPreference == .jitFirst }
        set { executionPreference = newValue ? .jitFirst : .forceStandard }
    }

    public var isEffectivelyEnabled: Bool {
        isAvailable && executionPreference == .jitFirst
    }

    public func effectiveJITEnabled(for overrideMode: GameJITOverride) -> Bool {
        switch overrideMode {
        case .inherit:
            return isEffectivelyEnabled
        case .preferJIT:
            return isAvailable
        case .forceInterpreter:
            return false
        }
    }

    public var badgeText: String {
        isEffectivelyEnabled ? "⚡ JIT" : "标准"
    }
}
