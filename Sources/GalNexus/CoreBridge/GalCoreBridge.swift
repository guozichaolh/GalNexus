import Foundation
import GalCoreABI

public struct DialogueHookEvent: Identifiable, Equatable {
    public let id: UUID
    public let speaker: String
    public let text: String
    public let timestamp: Date

    public init(id: UUID = UUID(), speaker: String, text: String, timestamp: Date = Date()) {
        self.id = id
        self.speaker = speaker
        self.text = text
        self.timestamp = timestamp
    }
}

public struct RegisteredCoreInfo: Identifiable, Hashable {
    public var id: String { coreID }
    public let coreID: String
    public let displayName: String
    public let version: String
    public let licenseSPDX: String
    public let supportsSavestates: Bool
    public let supportsTextHook: Bool
}

@MainActor
public final class GalCoreBridge: ObservableObject {
    @Published public private(set) var latestDialogue: DialogueHookEvent?
    @Published public private(set) var dialogueHistory: [DialogueHookEvent] = []
    @Published public private(set) var registeredCores: [RegisteredCoreInfo] = []
    @Published public private(set) var isNativeCoreActive: Bool = false
    @Published public private(set) var isWAMRSandboxReady: Bool = false

    private var activeHandle: OpaquePointer?
    private var activeJITOverride: GameJITOverride = .inherit
    private let maxHistoryCount = 200

    public var currentActiveJITOverride: GameJITOverride {
        activeJITOverride
    }

    public init(autoInitialize: Bool = true) {
        if autoInitialize {
            registerBuiltinNativeCores()
            probeWAMRSandbox()
        }
        refreshRegisteredCores()
    }

    public func registerBuiltinNativeCores() {
        if getenv("GALNEXUS_RENPY_RUNTIME_ZIP") == nil {
            let candidates: [Bundle] = [Bundle.main, Bundle(for: GalCoreBridge.self)]
            for bundle in candidates {
                if let zipURL = bundle.url(forResource: "renpy_runtime", withExtension: "zip") {
                    setenv("GALNEXUS_RENPY_RUNTIME_ZIP", zipURL.path, 0)
                    break
                }
            }
        }
        if getenv("GALNEXUS_RUBY_STDLIB_ZIP") == nil {
            let candidates: [Bundle] = [Bundle.main, Bundle(for: GalCoreBridge.self)]
            for bundle in candidates {
                if let zipURL = bundle.url(forResource: "ruby_stdlib", withExtension: "zip") {
                    setenv("GALNEXUS_RUBY_STDLIB_ZIP", zipURL.path, 0)
                    break
                }
            }
        }
        _ = gal_core_ons_register()
        _ = gal_core_vnds_register()
        _ = gal_core_kirikiri_register()
        _ = gal_core_renpy_register()
        _ = gal_core_avg32_register()
        _ = gal_core_reallive_register()
        _ = gal_core_xsystem35_register()
        _ = gal_core_easyrpg_register()
        _ = gal_core_xsystem4_register()
        _ = gal_core_mkxpz_register()
        _ = gal_core_bgi_register()
        _ = gal_core_catsystem2_register()
        _ = gal_core_artemis_register()
        _ = gal_core_siglus_register()
        _ = gal_core_yuris_register()
        _ = gal_core_win32_register()
        _ = gal_core_droid_register()
    }

    public func probeWAMRSandbox() {
        if gal_wasm_init(false, 32) == GAL_OK {
            isWAMRSandboxReady = true
            gal_wasm_shutdown()
        } else {
            isWAMRSandboxReady = false
        }
    }

    public func refreshRegisteredCores() {
        let total = gal_core_list_descriptors(nil, 0)
        guard total > 0 else {
            registeredCores = []
            return
        }
        var buffer = [UnsafePointer<gal_core_descriptor_t>?](repeating: nil, count: total)
        let actual = buffer.withUnsafeMutableBufferPointer { ptr in
            gal_core_list_descriptors(ptr.baseAddress, total)
        }
        var items: [RegisteredCoreInfo] = []
        items.reserveCapacity(actual)
        for i in 0..<actual {
            guard let descPtr = buffer[i] else { continue }
            let desc = descPtr.pointee
            let coreID = desc.core_id.map { String(cString: $0) } ?? "unknown"
            let displayName = desc.display_name.map { String(cString: $0) } ?? coreID
            let version = desc.version.map { String(cString: $0) } ?? "0.0.0"
            let license = desc.license_spdx.map { String(cString: $0) } ?? "Unknown"
            items.append(
                RegisteredCoreInfo(
                    coreID: coreID,
                    displayName: displayName,
                    version: version,
                    licenseSPDX: license,
                    supportsSavestates: desc.supports_savestates,
                    supportsTextHook: desc.supports_text_hook
                )
            )
        }
        registeredCores = items
    }

    public func publishDialogueHook(speaker: String, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let prev = latestDialogue, prev.text == trimmed, prev.speaker == speaker {
            return
        }
        let event = DialogueHookEvent(speaker: speaker, text: trimmed)
        latestDialogue = event
        dialogueHistory.append(event)
        if dialogueHistory.count > maxHistoryCount {
            dialogueHistory.removeFirst(dialogueHistory.count - maxHistoryCount)
        }
    }

    public func clearDialogueHistory() {
        latestDialogue = nil
        dialogueHistory.removeAll()
    }

    public func attachActiveCore(_ handle: OpaquePointer?, jitOverride: GameJITOverride = .inherit) {
        activeHandle = handle
        activeJITOverride = jitOverride
        isNativeCoreActive = (handle != nil)
    }

    public func detachActiveCore(_ handle: OpaquePointer?) {
        if handle == nil || activeHandle == handle {
            activeHandle = nil
            activeJITOverride = .inherit
            isNativeCoreActive = false
        }
    }

    public func notifyActiveCoreJITChanged(available: Bool, enabled: Bool, cacheLimitMB: UInt32) {
        guard let handle = activeHandle else { return }
        gal_core_notify_jit_state_changed(handle, available, enabled, cacheLimitMB)
    }

    public func notifyActiveCoreMemoryPressure(_ level: gal_memory_pressure_t) {
        guard let handle = activeHandle else { return }
        gal_core_notify_memory_pressure(handle, level)
    }

    public func sendActionToActiveCore(_ action: gal_action_t) -> Bool {
        guard let handle = activeHandle else { return false }
        var event = gal_input_event_t()
        event.type = GAL_INPUT_ACTION
        event.action = action
        return gal_core_send_input(handle, &event) == GAL_OK
    }

    public func teardownActiveCore() {
        if activeHandle != nil {
            gal_core_teardown(&activeHandle)
            activeHandle = nil
        }
        activeJITOverride = .inherit
        isNativeCoreActive = false
    }
}
