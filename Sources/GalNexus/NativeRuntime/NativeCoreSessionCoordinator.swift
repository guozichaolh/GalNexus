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
    @Published public private(set) var currentFPS: Double = 0
    @Published public private(set) var isPaused: Bool = false
    @Published public private(set) var redrawTick: UInt64 = 0
    @Published public private(set) var activeViewportSize: (UInt32, UInt32) = (1280, 720)
    public var emulationSpeed: EmulationSpeedMultiplier = .x1
    public var activeProfile: EmulatorControlProfile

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
    private var saveDirectoryURL: URL?
    private var hasStartedCore = false
    private var hasCleanedUp = false
    private var memPressureToken: UUID?
    private var autoSaveTimer: Timer?
    private var resignObserver: NSObjectProtocol?
    private var speedStepAccumulator: Double = 0
    private var fpsFrameCount: Int = 0
    private var fpsWindowStart: CFTimeInterval = 0
    private var lastFrameRateCap: FrameRateCap = .fps60
    private var lastAutoSaveIntervalMin: Int = 3
    private var macroTask: Task<Void, Never>?
    private var sessionStartDate: Date?
    private var hasRecordedPlayTime: Bool = false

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
        self.activeProfile = game.gestureProfile.emulatorProfile
        self.emulationSpeed = game.gestureProfile.emulatorProfile.emulationSpeed
        self.lastFrameRateCap = game.gestureProfile.emulatorProfile.frameRateCap
        self.lastAutoSaveIntervalMin = game.gestureProfile.emulatorProfile.autoSaveIntervalMinutes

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
            memoryManager.releaseActiveArena()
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
        self.saveDirectoryURL = saveDir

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
            resolvedLocation?.stopAccessIfNeeded()
            resolvedLocation = nil
            memoryManager.releaseActiveArena()
            loadError = "原生核心初始化失败 (\(coreID), rc=\(initRC.rawValue))"
            isStarting = false
            return
        }

        let resolvedDims = activeProfile.resolvedViewportDimensions()
        self.activeViewportSize = resolvedDims
        let launchScale = Float(min(max(activeProfile.renderScaleFactor, 0.5), 1.5))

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
                    launch.viewport_width = resolvedDims.width
                    launch.viewport_height = resolvedDims.height
                    launch.viewport_scale = launchScale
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
            resolvedLocation?.stopAccessIfNeeded()
            resolvedLocation = nil
            memoryManager.releaseActiveArena()
            loadError = errMsg
            isStarting = false
            return
        }

        self.coreHandle = validHandle
        coreBridge.attachActiveCore(validHandle, jitOverride: game.jitOverride)
        library.markPlayed(id: game.id)
        audioHost.start(coreHandle: validHandle, config: activeProfile.audioConfig)

        memPressureToken = memoryManager.registerEvictionHandler { [weak self] level in
            if let handle = self?.currentHandle() {
                gal_core_notify_memory_pressure(handle, level)
            }
        }

        registerBackgroundAutoSaveObserver()
        configureAutoSaveTimer(intervalMinutes: activeProfile.autoSaveIntervalMinutes)
        startDisplayLoop()
        sessionStartDate = Date()
        hasRecordedPlayTime = false
        isPaused = false
        redrawTick &+= 1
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
        ev.key_code = spec.sdlKeyCode
        gal_core_send_input(handle, &ev)
    }

    public func handleEmulatorBindingPress(
        _ binding: EmulatorKeyBinding,
        onToggleSpeed: () -> Void = {},
        onScreenshot: (() -> Void)? = nil,
        onTogglePause: (() -> Void)? = nil,
        onSoftReset: (() -> Void)? = nil
    ) {
        if let spec = binding.virtualKeySpec {
            sendVirtualKey(isDown: true, spec: spec)
            return
        }
        switch binding {
        case .actionQuickSave:
            quickSave()
        case .actionQuickLoad:
            quickLoad()
        case .actionScreenshot:
            (onScreenshot ?? captureScreenshot)()
        case .actionFastForwardToggle:
            onToggleSpeed()
        case .actionPauseToggle:
            (onTogglePause ?? togglePause)()
        case .actionSoftReset:
            if let onSoftReset {
                onSoftReset()
            } else {
                softReset(with: activeProfile)
            }
        default:
            if let action = binding.nativeAction {
                sendAction(action)
            }
        }
    }

    public func handleEmulatorBindingRelease(_ binding: EmulatorKeyBinding) {
        if let spec = binding.virtualKeySpec {
            sendVirtualKey(isDown: false, spec: spec)
            return
        }
        if binding == .actionSkipHold {
            sendAction(GAL_ACTION_SKIP_HOLD_END)
        }
    }

    public func setTextHookEnabled(_ enabled: Bool) {
        guard let handle = coreHandle else { return }
        gal_core_set_text_hook(handle, enabled)
    }

    public func quickSave() {
        saveState(slot: 0)
    }

    public func quickLoad() {
        loadState(slot: 0)
    }

    public func listSaveSlots(maxSlots: Int = 6) -> [SaveStateSlotInfo] {
        guard let saveDir = saveDirectoryURL else {
            return (0..<maxSlots).map { SaveStateSlotInfo(slot: $0, exists: false) }
        }
        let fm = FileManager.default
        var slotIDs = Array(0..<maxSlots)
        let autoURL = saveDir.appendingPathComponent("quicksave_slot\(EmulatorControlProfile.autoSaveSlotID).sav")
        if fm.fileExists(atPath: autoURL.path) {
            slotIDs.insert(EmulatorControlProfile.autoSaveSlotID, at: 0)
        }
        return slotIDs.map { slot in
            let fileURL = saveDir.appendingPathComponent("quicksave_slot\(slot).sav")
            let thumbURL = saveDir.appendingPathComponent("slot_\(slot).png")
            guard fm.fileExists(atPath: fileURL.path),
                  let attrs = try? fm.attributesOfItem(atPath: fileURL.path) else {
                return SaveStateSlotInfo(slot: slot, exists: false)
            }
            let thumb = UIImage(contentsOfFile: thumbURL.path)
            return SaveStateSlotInfo(
                slot: slot,
                exists: true,
                updatedAt: attrs[.modificationDate] as? Date,
                fileSizeBytes: (attrs[.size] as? NSNumber)?.int64Value ?? 0,
                thumbnail: thumb
            )
        }
    }

    public func saveState(slot: Int, silent: Bool = false) {
        guard let handle = coreHandle else { return }
        if let saveDir = saveDirectoryURL {
            let fm = FileManager.default
            try? fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
            let slotURL = saveDir.appendingPathComponent("quicksave_slot\(slot).sav")
            if slot >= 0 && slot != EmulatorControlProfile.autoSaveSlotID && fm.fileExists(atPath: slotURL.path) {
                let bakURL = saveDir.appendingPathComponent("quicksave_slot\(slot).sav.bak")
                try? fm.removeItem(at: bakURL)
                try? fm.copyItem(at: slotURL, to: bakURL)
            }
            let rc = slotURL.path.withCString { cPath in
                gal_core_save_state(handle, UInt32(slot), cPath)
            }
            if rc == GAL_OK {
                if let png = captureCurrentFramePNGData() {
                    try? png.write(to: saveDir.appendingPathComponent("slot_\(slot).png"), options: .atomic)
                }
                if !silent {
                    let label = slot == EmulatorControlProfile.autoSaveSlotID ? "自动存档" : "Slot \(slot)"
                    showToast("已保存即时存档（\(label)）")
                }
                return
            }
        }
        if !silent {
            sendAction(GAL_ACTION_QUICK_SAVE)
            showToast("已触发核心快速存档")
        }
    }

    public func loadState(slot: Int) {
        guard let handle = coreHandle else { return }
        if let saveDir = saveDirectoryURL {
            let slotURL = saveDir.appendingPathComponent("quicksave_slot\(slot).sav")
            if FileManager.default.fileExists(atPath: slotURL.path) {
                let rc = slotURL.path.withCString { cPath in
                    gal_core_load_state(handle, UInt32(slot), cPath)
                }
                if rc == GAL_OK {
                    redrawTick &+= 1
                    let label = slot == EmulatorControlProfile.autoSaveSlotID ? "自动存档" : "Slot \(slot)"
                    showToast("已读取即时存档（\(label)）")
                    return
                }
            }
        }
        sendAction(GAL_ACTION_QUICK_LOAD)
        showToast("已触发核心快速读档")
    }

    public func deleteSaveSlot(slot: Int) {
        guard let saveDir = saveDirectoryURL else { return }
        try? FileManager.default.removeItem(at: saveDir.appendingPathComponent("quicksave_slot\(slot).sav"))
        try? FileManager.default.removeItem(at: saveDir.appendingPathComponent("slot_\(slot).png"))
    }

    public func canUndoSlot(_ slot: Int) -> Bool {
        guard slot >= 0 && slot != EmulatorControlProfile.autoSaveSlotID, let saveDir = saveDirectoryURL else { return false }
        return FileManager.default.fileExists(atPath: saveDir.appendingPathComponent("quicksave_slot\(slot).sav.bak").path)
    }

    public func undoSlotOverwrite(slot: Int) {
        guard let saveDir = saveDirectoryURL else { return }
        let fm = FileManager.default
        let bakURL = saveDir.appendingPathComponent("quicksave_slot\(slot).sav.bak")
        let slotURL = saveDir.appendingPathComponent("quicksave_slot\(slot).sav")
        guard fm.fileExists(atPath: bakURL.path) else {
            showToast("Slot \(slot) 暂无可撤销备份")
            return
        }
        do {
            if fm.fileExists(atPath: slotURL.path) {
                try fm.removeItem(at: slotURL)
            }
            try fm.moveItem(at: bakURL, to: slotURL)
            showToast("已撤销 Slot \(slot) 的最近一次覆盖")
        } catch {
            showToast("撤销覆盖失败: \(error.localizedDescription)")
        }
    }

    public func saveFileURL(for slot: Int) -> URL? {
        guard let saveDir = saveDirectoryURL else { return nil }
        let url = saveDir.appendingPathComponent("quicksave_slot\(slot).sav")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func importSaveFile(from sourceURL: URL, to slot: Int) -> Bool {
        guard let saveDir = saveDirectoryURL else { return false }
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
        let destURL = saveDir.appendingPathComponent("quicksave_slot\(slot).sav")
        do {
            try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
            showToast("已导入外部存档至 Slot \(slot)")
            return true
        } catch {
            showToast("导入存档失败: \(error.localizedDescription)")
            return false
        }
    }

    public func applyProfileChanges(_ profile: EmulatorControlProfile) {
        activeProfile = profile
        emulationSpeed = profile.emulationSpeed
        audioHost.applyConfig(profile.audioConfig)

        if profile.frameRateCap != lastFrameRateCap {
            lastFrameRateCap = profile.frameRateCap
            updateDisplayLinkFrameRate(profile.frameRateCap)
        }
        if profile.autoSaveIntervalMinutes != lastAutoSaveIntervalMin {
            lastAutoSaveIntervalMin = profile.autoSaveIntervalMinutes
            configureAutoSaveTimer(intervalMinutes: profile.autoSaveIntervalMinutes)
        }
    }

    public func togglePause() {
        setPaused(!isPaused)
    }

    public func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        displayLink?.isPaused = paused
        audioHost.setPaused(paused)
        showToast(paused ? "已暂停运行" : "已恢复运行")
    }

    public func stepSingleFrame() {
        guard let handle = coreHandle else { return }
        if !isPaused {
            isPaused = true
            displayLink?.isPaused = true
            audioHost.setPaused(true)
        }
        _ = gal_core_frame_step(handle, 1.0 / 60.0)
        redrawTick &+= 1
    }

    public func softReset(with profile: EmulatorControlProfile) {
        guard metalLayerPtr != nil else { return }
        activeProfile = profile
        emulationSpeed = profile.emulationSpeed
        if profile.autoSaveOnExit && coreHandle != nil {
            saveState(slot: EmulatorControlProfile.autoSaveSlotID, silent: true)
        }
        cleanup()
        hasStartedCore = false
        hasCleanedUp = false
        isPaused = false
        startCore()
        showToast("已软重启原生核心（\(activeViewportSize.0)×\(activeViewportSize.1)）")
    }

    public func hotSwitchEncoding(_ option: TextEncodingOption) {
        guard let handle = coreHandle else { return }
        option.rawValue.withCString { cEnc in
            gal_core_set_encoding_override(handle, cEnc)
        }
        library.updateGame(id: game.id) { $0.encodingOverride = option }
        showToast("已热切换编码：\(option.displayName)")
    }

    public func purgeMemoryCache() {
        if let handle = coreHandle {
            gal_core_notify_memory_pressure(handle, GAL_MEM_PRESSURE_CRITICAL)
        }
        memoryManager.refresh()
        showToast("已释放核心缓存（可用 \(memoryManager.availableMemoryMB) MB）")
    }

    public func executeMacro(_ macro: EmulatorMacro) {
        macroTask?.cancel()
        macroTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let delayNs = UInt64(max(30, macro.stepIntervalMs)) * 1_000_000
            for step in macro.steps {
                if Task.isCancelled { break }
                self.handleEmulatorBindingPress(step)
                try? await Task.sleep(nanoseconds: delayNs / 2)
                self.handleEmulatorBindingRelease(step)
                try? await Task.sleep(nanoseconds: delayNs)
            }
            self.showToast("宏执行完毕：\(macro.name)")
        }
    }

    private func captureCurrentFramePNGData() -> Data? {
        var surface = gal_video_surface_t()
        var pixelCopy: Data?
        var imgWidth = 0
        var imgHeight = 0
        var imgStride = 0
        var isRGBA = true

        gal_sdl_host_lock_frame()
        var gotSurface = false
        if let handle = coreHandle {
            gotSurface = (gal_core_get_video_surface(handle, &surface) == GAL_OK)
        } else {
            gotSurface = gal_sdl_host_get_latest_frame(&surface)
        }
        if gotSurface,
           surface.width > 0,
           surface.height > 0,
           surface.stride_bytes > 0,
           let ptr = surface.pixel_buffer {
            let byteCount = Int(surface.stride_bytes) * Int(surface.height)
            if byteCount > 0 {
                pixelCopy = Data(bytes: ptr, count: byteCount)
                imgWidth = Int(surface.width)
                imgHeight = Int(surface.height)
                imgStride = Int(surface.stride_bytes)
                isRGBA = (surface.pixel_format == GAL_PIXEL_FORMAT_RGBA8888)
            }
        }
        gal_sdl_host_unlock_frame()

        if let pixelCopy, imgWidth > 0, imgHeight > 0 {
            let bitmapInfo: CGBitmapInfo = isRGBA
                ? CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
                : CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            if let provider = CGDataProvider(data: pixelCopy as CFData),
               let cgImage = CGImage(
                   width: imgWidth,
                   height: imgHeight,
                   bitsPerComponent: 8,
                   bitsPerPixel: 32,
                   bytesPerRow: imgStride,
                   space: CGColorSpaceCreateDeviceRGB(),
                   bitmapInfo: bitmapInfo,
                   provider: provider,
                   decode: nil,
                   shouldInterpolate: false,
                   intent: .defaultIntent
               ) {
                return UIImage(cgImage: cgImage).pngData()
            }
        }

        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        if let window {
            let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
            let image = renderer.image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
            return image.pngData()
        }
        return nil
    }

    public func captureScreenshot() {
        guard let pngData = captureCurrentFramePNGData(),
              let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            showToast("截图失败")
            return
        }
        let dir = docs.appendingPathComponent("Screenshots", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fileURL = dir.appendingPathComponent("GalNexus-\(Int(Date().timeIntervalSince1970)).png")
            try pngData.write(to: fileURL, options: .atomic)
            showToast("已保存截图至 文件/GalNexus/Screenshots")
        } catch {
            showToast("截图写入失败: \(error.localizedDescription)")
        }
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
        if !hasRecordedPlayTime, let start = sessionStartDate {
            hasRecordedPlayTime = true
            let elapsed = Date().timeIntervalSince(start)
            if elapsed >= 1.0 {
                library.recordPlayDuration(id: game.id, seconds: elapsed)
            }
        }
        if activeProfile.autoSaveOnExit && coreHandle != nil {
            saveState(slot: EmulatorControlProfile.autoSaveSlotID, silent: true)
        }
        hasCleanedUp = true

        macroTask?.cancel()
        macroTask = nil
        autoSaveTimer?.invalidate()
        autoSaveTimer = nil
        if let obs = resignObserver {
            NotificationCenter.default.removeObserver(obs)
            resignObserver = nil
        }

        displayLink?.invalidate()
        displayLink = nil

        audioHost.stop()

        if let token = memPressureToken {
            memoryManager.removeEvictionHandler(token)
            memPressureToken = nil
        }

        if coreHandle != nil {
            coreBridge.detachActiveCore(coreHandle)
            gal_core_teardown(&coreHandle)
            coreHandle = nil
        }

        resolvedLocation?.stopAccessIfNeeded()
        resolvedLocation = nil
        memoryManager.releaseActiveArena()
    }

    private func startDisplayLoop() {
        let link = CADisplayLink(target: self, selector: #selector(handleFrameTick(_:)))
        let cap = Float(activeProfile.frameRateCap.rawValue)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, cap), maximum: cap, preferred: cap)
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    private func updateDisplayLinkFrameRate(_ cap: FrameRateCap) {
        guard let link = displayLink else { return }
        let fps = Float(cap.rawValue)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, fps), maximum: fps, preferred: fps)
    }

    private func registerBackgroundAutoSaveObserver() {
        guard resignObserver == nil else { return }
        resignObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.activeProfile.autoSaveOnExit, self.coreHandle != nil else { return }
                self.saveState(slot: EmulatorControlProfile.autoSaveSlotID, silent: true)
            }
        }
    }

    private func configureAutoSaveTimer(intervalMinutes: Int) {
        autoSaveTimer?.invalidate()
        autoSaveTimer = nil
        guard intervalMinutes > 0 else { return }
        let secs = TimeInterval(intervalMinutes * 60)
        autoSaveTimer = Timer.scheduledTimer(withTimeInterval: secs, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isPaused, self.coreHandle != nil else { return }
                self.saveState(slot: EmulatorControlProfile.autoSaveSlotID, silent: true)
            }
        }
    }

    @objc private func handleFrameTick(_ link: CADisplayLink) {
        guard let handle = coreHandle else { return }
        let rawDt = link.targetTimestamp - link.timestamp
        let baseDt = min(max(rawDt > 0 ? rawDt : (1.0 / 60.0), 1.0 / 120.0), 1.0 / 15.0)
        let speed = emulationSpeed.rawValue

        if speed <= 1.0 {
            let rc = gal_core_frame_step(handle, baseDt * speed)
            if rc == GAL_ERR_CANCELLED {
                showToast("游戏已退出")
            }
            fpsFrameCount += 1
        } else {
            speedStepAccumulator += speed
            let steps = min(3, Int(speedStepAccumulator))
            speedStepAccumulator -= Double(steps)
            for _ in 0..<max(1, steps) {
                let rc = gal_core_frame_step(handle, baseDt)
                if rc == GAL_ERR_CANCELLED {
                    showToast("游戏已退出")
                    break
                }
                fpsFrameCount += 1
            }
        }

        let now = CACurrentMediaTime()
        if fpsWindowStart == 0 {
            fpsWindowStart = now
        } else if now - fpsWindowStart >= 1.0 {
            currentFPS = Double(fpsFrameCount) / (now - fpsWindowStart)
            fpsFrameCount = 0
            fpsWindowStart = now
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
        return encodingService.resolvedFallbackFontPath()
    }
}
