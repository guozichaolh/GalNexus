import Foundation
import GalCoreABI
import QuartzCore
import UIKit

private func galNativeLogCallback(
    _ level: gal_log_level_t,
    _ coreID: UnsafePointer<CChar>?,
    _ message: UnsafePointer<CChar>?,
    _ userdata: UnsafeMutableRawPointer?
) {
    _ = level
    _ = coreID
    guard let userdata, let message else { return }
    let text = String(cString: message)
    let boxPtr = Unmanaged<NativeLogReceiverBox>.fromOpaque(userdata)
    let receiver = boxPtr.takeUnretainedValue()
    receiver.onLog(text)
}

private func galNativeTextHookCallback(
    _ speaker: UnsafePointer<CChar>?,
    _ utf8Text: UnsafePointer<CChar>?,
    _ userdata: UnsafeMutableRawPointer?
) {
    guard let userdata, let utf8Text else { return }
    let spk = speaker.map { String(cString: $0) } ?? ""
    let txt = String(cString: utf8Text)
    let receiver = Unmanaged<NativeLogReceiverBox>.fromOpaque(userdata).takeUnretainedValue()
    receiver.onTextHook(spk, txt)
}

private final class NativeLogReceiverBox: @unchecked Sendable {
    var onLog: (String) -> Void = { _ in }
    var onTextHook: (String, String) -> Void = { _, _ in }
}

@MainActor
public final class NativeCoreSessionCoordinator: ObservableObject {
    @Published public private(set) var isStarting: Bool = true
    @Published public private(set) var loadError: String?
    @Published public private(set) var toastMessage: String?

    public let game: GameEntry
    private let library: GameLibraryStore
    private let jitManager: GalJITManager
    private let coreBridge: GalCoreBridge
    private let encodingService: EncodingService
    private let memoryManager: MemoryBudgetManager

    private let audioHost = GalAudioEngineHost()
    private let callbackBox = NativeLogReceiverBox()

    nonisolated(unsafe) private var coreHandle: OpaquePointer?
    private var metalLayerPtr: UnsafeMutableRawPointer?
    private var displayLink: CADisplayLink?
    private var resolvedLocation: ResolvedGameLocation?
    private var hasStartedCore = false
    private var hasCleanedUp = false
    private var memPressureToken: UUID?

    public init(
        game: GameEntry,
        library: GameLibraryStore,
        jitManager: GalJITManager,
        coreBridge: GalCoreBridge,
        encodingService: EncodingService,
        memoryManager: MemoryBudgetManager
    ) {
        self.game = game
        self.library = library
        self.jitManager = jitManager
        self.coreBridge = coreBridge
        self.encodingService = encodingService
        self.memoryManager = memoryManager

        callbackBox.onTextHook = { [weak coreBridge] speaker, text in
            Task { @MainActor in
                coreBridge?.publishDialogueHook(speaker: speaker, text: text)
            }
        }
        callbackBox.onLog = { [weak self] msg in
            Task { @MainActor in
                if msg.lowercased().contains("error") {
                    self?.showToast(msg)
                }
            }
        }
    }

    nonisolated public func currentHandle() -> OpaquePointer? {
        coreHandle
    }

    public func setMetalLayer(_ layerPtr: UnsafeMutableRawPointer?) {
        self.metalLayerPtr = layerPtr
        if !hasStartedCore {
            startCore()
        }
    }

    public func startCore() {
        guard !hasStartedCore else { return }
        hasStartedCore = true
        isStarting = true
        loadError = nil

        coreBridge.registerBuiltinNativeCores()
        let arenaTier: MemoryArenaTier
        switch game.effectiveEngine.camp {
        case .tier2Win32: arenaTier = .tier2Win32
        case .tier3Android: arenaTier = .tier3Android
        default: arenaTier = .tier1NativeOrWeb
        }
        memoryManager.acquireArena(arenaTier)
        jitManager.refreshStatus(reason: .preGameLaunch)

        let loc: ResolvedGameLocation
        do {
            loc = try library.resolveLocation(for: game)
        } catch {
            loadError = "无法解析游戏路径书签，请在「导入」页重新挂载该目录 (\(error.localizedDescription))。"
            isStarting = false
            return
        }
        self.resolvedLocation = loc
        let resolvedRoot = loc.rootURL

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let saveDir = docs.appendingPathComponent("GalNexusSaves/\(game.id.uuidString)", isDirectory: true)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let cacheDir = caches.appendingPathComponent("GalCoreCache/\(game.id.uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let jitEnabled = jitManager.effectiveJITEnabled(for: game.jitOverride)
        let coreID = game.effectiveEngine.defaultCoreID
        let defaultEnc = game.encodingOverride.rawValue
        let customFontPath = resolveCustomFontPath()

        var handle: OpaquePointer?
        let udPtr = Unmanaged.passUnretained(callbackBox).toOpaque()

        let initRC: gal_result_t = saveDir.path.withCString { cSave in
            cacheDir.path.withCString { cCache in
                encodingService.fontsDirectory.path.withCString { cFonts in
                    defaultEnc.withCString { cEnc in
                        var cfg = gal_core_init_config_t()
                        cfg.abi_version = GAL_CORE_ABI_VERSION
                        cfg.jit_available = jitManager.isAvailable
                        cfg.jit_enabled = jitEnabled
                        cfg.jit_ring_buffer_enabled = true
                        cfg.jit_code_cache_limit_mb = jitManager.jitCacheLimitMB
                        cfg.txm_active = (jitManager.txmStatus == .detected)
                        cfg.texture_cache_limit_mb = memoryManager.recommendedTextureCacheMB
                        cfg.low_memory_evict_threshold_mb = memoryManager.lowMemoryEvictThresholdMB
                        cfg.save_dir_path = cSave
                        cfg.cache_dir_path = cCache
                        cfg.font_dir_path = cFonts
                        cfg.default_encoding = cEnc
                        cfg.native_metal_layer = metalLayerPtr
                        cfg.log_cb = galNativeLogCallback
                        cfg.text_hook_cb = galNativeTextHookCallback
                        cfg.host_userdata = udPtr
                        return coreID.withCString { cCoreID in
                            gal_core_init(cCoreID, &cfg, &handle)
                        }
                    }
                }
            }
        }

        guard initRC == GAL_OK, let validHandle = handle else {
            loadError = "原生核心初始化失败 (\(coreID), rc=\(initRC.rawValue))"
            isStarting = false
            return
        }

        let entryArg: String? = (game.effectiveEngine == .renpy && game.renpyForcePy2Compat == true) ? "py2" : nil
        let loadRC: gal_result_t = resolvedRoot.path.withCString { cRoot in
            let encStr = game.encodingOverride.rawValue
            return encStr.withCString { cEnc in
                let fontPtrHelper: (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> gal_result_t = { cFont, cEntry in
                    var launch = gal_game_launch_params_t()
                    launch.game_root_path = cRoot
                    launch.entry_file_path = cEntry
                    launch.encoding_override = cEnc
                    launch.custom_font_path = cFont
                    launch.viewport_width = 1280
                    launch.viewport_height = 720
                    launch.viewport_scale = 2.0
                    return gal_core_load_game(validHandle, &launch)
                }
                if let customFontPath {
                    return customFontPath.withCString { fPtr in
                        if let entryArg {
                            return entryArg.withCString { fontPtrHelper(fPtr, $0) }
                        }
                        return fontPtrHelper(fPtr, nil)
                    }
                } else if let entryArg {
                    return entryArg.withCString { fontPtrHelper(nil, $0) }
                } else {
                    return fontPtrHelper(nil, nil)
                }
            }
        }

        if loadRC != GAL_OK {
            let errCStr = gal_core_get_last_error(validHandle)
            let errMsg = errCStr.map { String(cString: $0) } ?? "加载游戏脚本失败 (rc=\(loadRC.rawValue))"
            var tmp: OpaquePointer? = validHandle
            gal_core_teardown(&tmp)
            loadError = errMsg
            isStarting = false
            return
        }

        self.coreHandle = validHandle
        library.markPlayed(id: game.id)
        audioHost.start(coreHandle: validHandle)

        memPressureToken = memoryManager.registerEvictionHandler { [weak self] level in
            if let handle = self?.currentHandle() {
                gal_core_notify_memory_pressure(handle, level)
            }
        }

        startDisplayLoop()
        isStarting = false
    }

    public func sendNormalizedPointer(type: gal_input_type_t, nx: CGFloat, ny: CGFloat, rightButton: Bool = false) {
        guard let handle = coreHandle else { return }
        var ev = gal_input_event_t()
        ev.type = type
        ev.x = Float(min(max(nx, 0.0), 1.0))
        ev.y = Float(min(max(ny, 0.0), 1.0))
        ev.pointer_id = rightButton ? 2 : 1
        gal_core_send_input(handle, &ev)
    }

    public func sendAction(_ action: gal_action_t) {
        guard let handle = coreHandle else { return }
        var ev = gal_input_event_t()
        ev.type = GAL_INPUT_ACTION
        ev.action = action
        gal_core_send_input(handle, &ev)
    }

    public func sendVirtualKey(isDown: Bool, spec: VirtualKeySpec) {
        guard let handle = coreHandle else { return }
        var ev = gal_input_event_t()
        ev.type = isDown ? GAL_INPUT_KEY_DOWN : GAL_INPUT_KEY_UP
        // Map common keyCode integers to SDLK constants
        switch spec.keyCode {
        case 37: ev.key_code = 0x40000050 // SDLK_LEFT
        case 38: ev.key_code = 0x40000052 // SDLK_UP
        case 39: ev.key_code = 0x4000004F // SDLK_RIGHT
        case 40: ev.key_code = 0x40000051 // SDLK_DOWN
        case 13: ev.key_code = 13         // SDLK_RETURN
        case 27: ev.key_code = 27         // SDLK_ESCAPE
        case 16: ev.key_code = 0x400000E1 // SDLK_LSHIFT
        default: ev.key_code = UInt32(spec.keyCode)
        }
        gal_core_send_input(handle, &ev)
    }

    public func setTextHookEnabled(_ enabled: Bool) {
        guard let handle = coreHandle else { return }
        gal_core_set_text_hook(handle, enabled)
    }

    public func showToast(_ text: String) {
        toastMessage = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toastMessage == text {
                toastMessage = nil
            }
        }
    }

    public func cleanup() {
        guard !hasCleanedUp else { return }
        hasCleanedUp = true

        displayLink?.invalidate()
        displayLink = nil

        audioHost.stop()

        if let token = memPressureToken {
            memoryManager.removeEvictionHandler(token)
            memPressureToken = nil
        }

        if coreHandle != nil {
            gal_core_teardown(&coreHandle)
            coreHandle = nil
        }

        resolvedLocation?.stopAccessIfNeeded()
        resolvedLocation = nil
        memoryManager.releaseActiveArena()
    }

    private func startDisplayLoop() {
        let link = CADisplayLink(target: self, selector: #selector(handleFrameTick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    @objc private func handleFrameTick(_ link: CADisplayLink) {
        guard let handle = coreHandle else { return }
        let dt = link.targetTimestamp - link.timestamp
        let rc = gal_core_frame_step(handle, dt > 0 ? dt : (1.0 / 60.0))
        if rc == GAL_ERR_CANCELLED {
            showToast("游戏已退出")
        }
    }

    private func resolveCustomFontPath() -> String? {
        if let selectedName = game.customFontFileName {
            let url = encodingService.fontsDirectory.appendingPathComponent(selectedName)
            if FileManager.default.fileExists(atPath: url.path) {
                return url.path
            }
        }
        if let defaultFont = encodingService.windowsFontMappings["MS Gothic"] ?? encodingService.windowsFontMappings["SimHei"] {
            let url = encodingService.fontsDirectory.appendingPathComponent(defaultFont)
            if FileManager.default.fileExists(atPath: url.path) {
                return url.path
            }
        }
        return nil
    }
}
