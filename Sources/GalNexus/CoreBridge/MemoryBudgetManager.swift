import Foundation
import GalCoreABI
import UIKit

public enum MemoryArenaTier: String, CaseIterable {
    case none = "未分配"
    case tier1NativeOrWeb = "Tier 1 · 原生 / Web 核心竞技场"
    case tier2Win32 = "Tier 2 · GalWin32Core 竞技场 (Phase 7)"
    case tier3Android = "Tier 3 · GalDroidCore 竞技场 (Phase 8)"
}

@MainActor
public final class MemoryBudgetManager: ObservableObject {
    @Published public private(set) var physicalMemoryMB: UInt64 = 4096
    @Published public private(set) var availableMemoryMB: UInt64 = 1024
    @Published public private(set) var recommendedTextureCacheMB: UInt32 = 384
    @Published public private(set) var maxTextureCacheMB: UInt32 = 500
    @Published public private(set) var lowMemoryEvictThresholdMB: UInt32 = 250
    @Published public private(set) var isLowRAMDevice: Bool = true
    @Published public private(set) var warningCount: Int = 0
    @Published public private(set) var activeArena: MemoryArenaTier = .none

    nonisolated(unsafe) private var evictionCallbacks: [UUID: @Sendable (gal_memory_pressure_t) -> Void] = [:]
    private let callbacksLock = NSLock()
    private var warningObserver: NSObjectProtocol?

    public init() {
        refresh()
        warningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleMemoryWarning()
            }
        }
    }

    deinit {
        if let observer = warningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func refresh() {
        var snap = gal_memory_snapshot_t()
        gal_memory_get_snapshot(&snap)
        physicalMemoryMB = snap.physical_memory_bytes / (1024 * 1024)
        availableMemoryMB = snap.available_memory_bytes / (1024 * 1024)
        recommendedTextureCacheMB = snap.recommended_texture_cache_mb
        maxTextureCacheMB = snap.max_texture_cache_mb
        lowMemoryEvictThresholdMB = max(250, snap.low_memory_evict_threshold_mb)
        isLowRAMDevice = snap.is_low_ram_device
        if availableMemoryMB > 0 && availableMemoryMB < UInt64(lowMemoryEvictThresholdMB) {
            dispatchEviction(GAL_MEM_PRESSURE_CRITICAL)
        }
    }

    public func acquireArena(_ tier: MemoryArenaTier) {
        if activeArena != .none && activeArena != tier {
            releaseActiveArena()
        }
        activeArena = tier
        refresh()
    }

    public func releaseActiveArena() {
        dispatchEviction(GAL_MEM_PRESSURE_CRITICAL)
        activeArena = .none
        refresh()
    }

    @discardableResult
    nonisolated public func registerEvictionHandler(_ handler: @escaping @Sendable (gal_memory_pressure_t) -> Void) -> UUID {
        let token = UUID()
        callbacksLock.lock()
        evictionCallbacks[token] = handler
        callbacksLock.unlock()
        return token
    }

    nonisolated public func removeEvictionHandler(_ token: UUID) {
        callbacksLock.lock()
        evictionCallbacks.removeValue(forKey: token)
        callbacksLock.unlock()
    }

    public func handleMemoryWarning() {
        warningCount += 1
        refresh()
        let level: gal_memory_pressure_t = availableMemoryMB < UInt64(lowMemoryEvictThresholdMB)
            ? GAL_MEM_PRESSURE_CRITICAL
            : GAL_MEM_PRESSURE_WARNING
        dispatchEviction(level)
    }

    private func dispatchEviction(_ level: gal_memory_pressure_t) {
        callbacksLock.lock()
        let handlers = Array(evictionCallbacks.values)
        callbacksLock.unlock()
        for handler in handlers {
            handler(level)
        }
    }
}
