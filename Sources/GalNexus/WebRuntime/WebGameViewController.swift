import UIKit
import WebKit

private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

public final class WebGameSessionCoordinator: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    @Published public private(set) var isLoading: Bool = true
    @Published public private(set) var loadError: String?
    @Published public private(set) var toastMessage: String?
    @Published public private(set) var isPaused: Bool = false

    public let game: GameEntry
    private let saveStore: WebSavePersistenceStore
    private let coreBridge: GalCoreBridge
    private let encodingService: EncodingService
    private let library: GameLibraryStore

    private var server: LocalGameHTTPServer?
    private var resolvedLocation: ResolvedGameLocation?
    private weak var webView: WKWebView?
    private var gestureController: WebTouchGestureController?
    private var memoryHandlerToken: UUID?
    private var memoryManager: MemoryBudgetManager?
    private var onTouchActionHandler: ((TouchDispatcherEvent) -> Void)?
    private var activeProfile: EmulatorControlProfile
    private var autoSaveTimer: Timer?
    private var resignObserver: NSObjectProtocol?
    private var lastAutoSaveIntervalMin: Int = 3
    private var macroTask: Task<Void, Never>?
    private var sessionStartDate: Date?
    private var hasRecordedPlayTime: Bool = false

    @MainActor
    public init(
        game: GameEntry,
        library: GameLibraryStore,
        coreBridge: GalCoreBridge,
        encodingService: EncodingService,
        memoryManager: MemoryBudgetManager,
        onTouchAction: @escaping (TouchDispatcherEvent) -> Void
    ) {
        self.game = game
        self.library = library
        self.coreBridge = coreBridge
        self.encodingService = encodingService
        self.memoryManager = memoryManager
        self.onTouchActionHandler = onTouchAction
        self.activeProfile = game.gestureProfile.emulatorProfile
        self.lastAutoSaveIntervalMin = game.gestureProfile.emulatorProfile.autoSaveIntervalMinutes
        let saveDir = library.saveDirectory(for: game.id)
        self.saveStore = WebSavePersistenceStore(saveDirectory: saveDir)
        super.init()

        self.memoryHandlerToken = memoryManager.registerEvictionHandler { [weak self] _ in
            Task { @MainActor in
                self?.trimWebMemoryCache()
            }
        }
        registerAutoSaveLifecycle()
        configureAutoSaveTimer(intervalMinutes: activeProfile.autoSaveIntervalMinutes)
    }

    deinit {
        autoSaveTimer?.invalidate()
        if let obs = resignObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let token = memoryHandlerToken {
            memoryManager?.removeEvictionHandler(token)
            memoryHandlerToken = nil
        }
        server?.stop()
        resolvedLocation?.stopAccessIfNeeded()
    }

    @MainActor
    public func makeConfiguredWebView(gestureConfig: GestureConfig, textHookEnabled: Bool) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .nonPersistent()

        let ucc = WKUserContentController()
        ucc.add(WeakScriptMessageProxy(delegate: self), name: "galnexus")

        let scripts = WebBridgeScriptFactory.makeBootScripts(
            saveStore: saveStore,
            windowsFontMappings: encodingService.windowsFontMappings,
            customGameFontFileName: game.customFontFileName,
            textHookEnabled: textHookEnabled
        )
        for script in scripts {
            ucc.addUserScript(script)
        }
        config.userContentController = ucc

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.isOpaque = false
        wv.backgroundColor = .black
        wv.scrollView.backgroundColor = .black
        wv.scrollView.bounces = false
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 16.4, *) {
            wv.isInspectable = true
        }

        self.webView = wv
        let gestureCtrl = WebTouchGestureController(targetView: wv, config: gestureConfig) { [weak self] ev in
            self?.onTouchActionHandler?(ev)
        }
        self.gestureController = gestureCtrl
        return wv
    }

    @MainActor
    public func startGameServerAndLoad() {
        isLoading = true
        loadError = nil

        Task { @MainActor in
            do {
                let loc = try library.resolveLocation(for: game)
                self.resolvedLocation = loc
                let http = LocalGameHTTPServer(
                    rootURL: loc.rootURL,
                    isSecurityScoped: loc.isSecurityScoped,
                    fontsDirectory: encodingService.fontsDirectory,
                    saveStore: saveStore
                )
                self.server = http
                let baseURL = try await http.start()

                let relEntry = (game.webEntryRelativePath?.isEmpty == false) ? game.webEntryRelativePath! : "index.html"
                let encodedEntry = relEntry
                    .split(separator: "/")
                    .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
                    .joined(separator: "/")
                let targetURL = baseURL.appendingPathComponent(encodedEntry)
                self.sessionStartDate = Date()
                self.hasRecordedPlayTime = false
                self.webView?.load(URLRequest(url: targetURL))
                library.markPlayed(id: game.id)
            } catch {
                self.isLoading = false
                self.loadError = error.localizedDescription
            }
        }
    }

    public func updateGestureConfig(_ config: GestureConfig) {
        gestureController?.updateConfig(config)
    }

    public func dispatchAction(_ action: String, payloadJSON: String? = nil) {
        let js: String
        if let payloadJSON {
            js = "window.__galnexusDispatchAction && window.__galnexusDispatchAction('\(action)', \(payloadJSON));"
        } else {
            js = "window.__galnexusDispatchAction && window.__galnexusDispatchAction('\(action)');"
        }
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    public func sendVirtualKey(isDown: Bool, spec: VirtualKeySpec) {
        let payload = "{key:'\(spec.key)',code:'\(spec.code)',keyCode:\(spec.keyCode)}"
        dispatchAction(isDown ? "key_down" : "key_up", payloadJSON: payload)
    }

    public func setTextHookEnabled(_ enabled: Bool) {
        webView?.evaluateJavaScript("window.__galnexusSetTextHookEnabled && window.__galnexusSetTextHookEnabled(\(enabled ? "true" : "false"));", completionHandler: nil)
    }

    public func setEmulationSpeed(_ speed: EmulationSpeedMultiplier) {
        dispatchAction("set_speed", payloadJSON: "{speed:\(speed.rawValue)}")
    }

    public func applyProfile(_ profile: EmulatorControlProfile) {
        activeProfile = profile
        setEmulationSpeed(profile.emulationSpeed)
        dispatchAction("set_volume", payloadJSON: "{volume:\(profile.audioConfig.volume),muted:\(profile.audioConfig.isMuted ? "true" : "false")}")
        dispatchAction(
            "set_viewport",
            payloadJSON: "{scale:\(profile.renderScaleFactor),rendering:'\(profile.scalingFilter.webRenderingCSS)'}"
        )
        let adj = profile.colorAdjustment.clamped()
        dispatchAction(
            "set_color_filter",
            payloadJSON: "{brightness:\(adj.brightness),contrast:\(adj.contrast),saturation:\(adj.saturation)}"
        )
        if profile.autoSaveIntervalMinutes != lastAutoSaveIntervalMin {
            lastAutoSaveIntervalMin = profile.autoSaveIntervalMinutes
            configureAutoSaveTimer(intervalMinutes: profile.autoSaveIntervalMinutes)
        }
    }

    @MainActor
    public func togglePause() {
        setPaused(!isPaused)
    }

    @MainActor
    public func setPaused(_ paused: Bool) {
        isPaused = paused
        dispatchAction("pause_toggle", payloadJSON: "{paused:\(paused ? "true" : "false")}")
        showToast(paused ? "已暂停 Web 运行" : "已恢复 Web 运行")
    }

    @MainActor
    public func softReset() {
        saveAutoSlot()
        isPaused = false
        webView?.reload()
        showToast("已软重启 Web 游戏")
    }

    public func sendNormalizedPointerClick(nx: CGFloat, ny: CGFloat, rightButton: Bool = false) {
        let cx = min(max(Double(nx), 0.0), 1.0)
        let cy = min(max(Double(ny), 0.0), 1.0)
        dispatchAction("pointer_click", payloadJSON: "{nx:\(cx),ny:\(cy),rightButton:\(rightButton ? "true" : "false")}")
    }

    @MainActor
    public func evaluateCheat(js: String) async -> String {
        guard let webView else { return "WebView 未就绪" }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: ["code": js], options: []),
              let jsonStr = String(data: jsonData, encoding: .utf8) else {
            return "脚本编码失败"
        }
        let expr = "window.__galnexusDispatchAction ? String(window.__galnexusDispatchAction('eval_cheat', \(jsonStr))) : 'bridge unavailable'"
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(expr) { value, error in
                if let error {
                    continuation.resume(returning: "ERROR: \(error.localizedDescription)")
                } else if let value {
                    continuation.resume(returning: String(describing: value))
                } else {
                    continuation.resume(returning: "undefined")
                }
            }
        }
    }

    public func listLocalStorageEntries() -> [(String, String)] {
        saveStore.snapshotLocalStorage().sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    @MainActor
    public func updateLocalStorageEntry(key: String, value: String) {
        saveStore.setLocalStorageItem(key: key, value: value)
        guard let payloadData = try? JSONSerialization.data(withJSONObject: [key, value], options: []),
              let arrStr = String(data: payloadData, encoding: .utf8) else { return }
        let js = "(function(p){try{localStorage.setItem(p[0],p[1]);}catch(_){}})(\(arrStr));"
        webView?.evaluateJavaScript(js, completionHandler: nil)
        showToast("已写入 localStorage: \(key)")
    }

    @MainActor
    public func purgeWebCache() {
        trimWebMemoryCache()
        memoryManager?.refresh()
        showToast("已清理 WebKit 缓存")
    }

    @MainActor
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

    @MainActor
    public func handleEmulatorBindingPress(
        _ binding: EmulatorKeyBinding,
        onToggleSpeed: () -> Void = {},
        onTogglePause: (() -> Void)? = nil,
        onSoftReset: (() -> Void)? = nil
    ) {
        if let spec = binding.virtualKeySpec {
            sendVirtualKey(isDown: true, spec: spec)
            return
        }
        switch binding {
        case .actionQuickSave:
            saveState(slot: 0)
        case .actionQuickLoad:
            loadState(slot: 0)
        case .actionScreenshot:
            captureScreenshot()
        case .actionFastForwardToggle:
            onToggleSpeed()
        case .actionPauseToggle:
            (onTogglePause ?? togglePause)()
        case .actionSoftReset:
            (onSoftReset ?? softReset)()
        default:
            if let action = binding.webAction {
                dispatchAction(action)
            }
        }
    }

    @MainActor
    public func handleEmulatorBindingRelease(_ binding: EmulatorKeyBinding) {
        if let spec = binding.virtualKeySpec {
            sendVirtualKey(isDown: false, spec: spec)
            return
        }
        if binding == .actionSkipHold {
            dispatchAction("skip_hold_end")
        }
    }

    public func listSaveSlots(maxSlots: Int = 6) -> [SaveStateSlotInfo] {
        var slotIDs = Array(0..<maxSlots)
        if saveStore.slotMetadata(slot: EmulatorControlProfile.autoSaveSlotID).exists {
            slotIDs.insert(EmulatorControlProfile.autoSaveSlotID, at: 0)
        }
        return slotIDs.map { slot in
            let meta = saveStore.slotMetadata(slot: slot)
            let thumbURL = saveStore.slotThumbnailURL(for: slot)
            let thumb = meta.exists ? UIImage(contentsOfFile: thumbURL.path) : nil
            return SaveStateSlotInfo(
                slot: slot,
                exists: meta.exists,
                updatedAt: meta.updatedAt,
                fileSizeBytes: meta.sizeBytes,
                thumbnail: thumb
            )
        }
    }

    @MainActor
    public func saveState(slot: Int, silent: Bool = false) {
        dispatchAction("flush_storage")
        let saved = saveStore.saveSlotSnapshot(slot: slot)
        if saved, let webView {
            let thumbURL = saveStore.slotThumbnailURL(for: slot)
            webView.takeSnapshot(with: WKSnapshotConfiguration()) { image, _ in
                if let png = image?.pngData() {
                    try? png.write(to: thumbURL, options: .atomic)
                }
            }
        }
        if !silent {
            let label = slot == EmulatorControlProfile.autoSaveSlotID ? "自动存档" : "Slot \(slot)"
            showToast(saved ? "已保存 Web 存档槽 \(label)" : "存档槽保存失败")
        }
    }

    @MainActor
    public func saveAutoSlot() {
        saveState(slot: EmulatorControlProfile.autoSaveSlotID, silent: true)
    }

    public func exportSlotFileURL(slot: Int) -> URL? {
        let url = saveStore.slotFileURL(for: slot)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    @MainActor
    public func importSlotFile(from sourceURL: URL, to slot: Int) -> Bool {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
        let destURL = saveStore.slotFileURL(for: slot)
        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
            showToast("已导入 Web 存档至 Slot \(slot)")
            return true
        } catch {
            showToast("导入存档失败: \(error.localizedDescription)")
            return false
        }
    }

    @MainActor
    public func loadState(slot: Int) {
        guard saveStore.loadSlotSnapshot(slot: slot) else {
            showToast("Slot \(slot) 暂无存档")
            return
        }
        showToast("已读取 Web 存档槽 Slot \(slot)")
        webView?.reload()
    }

    public func deleteSaveSlot(slot: Int) {
        saveStore.deleteSlotSnapshot(slot: slot)
    }

    public func canUndoSlot(_ slot: Int) -> Bool {
        saveStore.canUndoSlotOverwrite(slot: slot)
    }

    @MainActor
    public func undoSlotOverwrite(slot: Int) {
        if saveStore.undoSlotOverwrite(slot: slot) {
            showToast("已撤销 Slot \(slot) 的最近一次覆盖")
        } else {
            showToast("Slot \(slot) 暂无可撤销备份")
        }
    }

    public func flushStorage() {
        dispatchAction("flush_storage")
        showToast("已同步存档到本地沙盒")
    }

    public func resumeAudioIfNeeded() {
        webView?.evaluateJavaScript("window.__galnexusResumeAudio && window.__galnexusResumeAudio();", completionHandler: nil)
    }

    @MainActor
    public func captureScreenshot() {
        guard let webView else { return }
        let snapConfig = WKSnapshotConfiguration()
        webView.takeSnapshot(with: snapConfig) { [weak self] image, error in
            guard let self, let image, error == nil, let data = image.pngData() else {
                Task { @MainActor in self?.showToast("截图失败") }
                return
            }
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            let dir = docs.appendingPathComponent("Screenshots", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fileURL = dir.appendingPathComponent("GalNexus-\(Int(Date().timeIntervalSince1970)).png")
            try? data.write(to: fileURL, options: .atomic)
            Task { @MainActor in
                self.showToast("已保存截图至 文件/GalNexus/Screenshots")
            }
        }
    }

    @MainActor
    public func showToast(_ text: String) {
        toastMessage = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if self.toastMessage == text {
                self.toastMessage = nil
            }
        }
    }

    public func cleanup() {
        macroTask?.cancel()
        macroTask = nil
        autoSaveTimer?.invalidate()
        autoSaveTimer = nil
        if let obs = resignObserver {
            NotificationCenter.default.removeObserver(obs)
            resignObserver = nil
        }
        if !hasRecordedPlayTime, let start = sessionStartDate {
            hasRecordedPlayTime = true
            let elapsed = Date().timeIntervalSince(start)
            if elapsed >= 1.0 {
                let lib = library
                let gid = game.id
                Task { @MainActor in
                    lib.recordPlayDuration(id: gid, seconds: elapsed)
                }
            }
        }
        if activeProfile.autoSaveOnExit {
            saveStore.saveSlotSnapshot(slot: EmulatorControlProfile.autoSaveSlotID)
        }
        if let token = memoryHandlerToken {
            let m = memoryManager
            memoryHandlerToken = nil
            Task { @MainActor in
                m?.removeEvictionHandler(token)
            }
        }
        gestureController?.detach()
        gestureController = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "galnexus")
        webView?.stopLoading()
        server?.stop()
        server = nil
        resolvedLocation?.stopAccessIfNeeded()
        resolvedLocation = nil
    }

    private func registerAutoSaveLifecycle() {
        guard resignObserver == nil else { return }
        resignObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.activeProfile.autoSaveOnExit else { return }
                self.saveAutoSlot()
            }
        }
    }

    private func configureAutoSaveTimer(intervalMinutes: Int) {
        autoSaveTimer?.invalidate()
        autoSaveTimer = nil
        guard intervalMinutes > 0 else { return }
        autoSaveTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(intervalMinutes * 60), repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isPaused, !self.isLoading else { return }
                self.saveAutoSlot()
            }
        }
    }

    private func trimWebMemoryCache() {
        WKWebsiteDataStore.nonPersistent().removeData(
            ofTypes: [WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeDiskCache],
            modifiedSince: Date.distantPast
        ) {}
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.isLoading = false
            self.applyProfile(self.activeProfile)
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            self.isLoading = false
            self.loadError = error.localizedDescription
        }
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor in
            self.showToast("WebKit 内存回收，正在自动恢复画面…")
            webView.reload()
        }
    }

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            guard let presenter = Self.topViewController() else {
                completionHandler()
                return
            }
            let alert = UIAlertController(title: self.game.title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler() })
            presenter.present(alert, animated: true)
        }
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        Task { @MainActor in
            guard let presenter = Self.topViewController() else {
                completionHandler(false)
                return
            }
            let alert = UIAlertController(title: self.game.title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
            presenter.present(alert, animated: true)
        }
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        Task { @MainActor in
            guard let presenter = Self.topViewController() else {
                completionHandler(nil)
                return
            }
            let alert = UIAlertController(title: self.game.title, message: prompt, preferredStyle: .alert)
            alert.addTextField { tf in
                tf.text = defaultText
            }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
            alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in
                completionHandler(alert.textFields?.first?.text)
            })
            presenter.present(alert, animated: true)
        }
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let root = windowScene.windows.first(where: \.isKeyWindow)?.rootViewController ?? windowScene.windows.first?.rootViewController else {
            return nil
        }
        var current = root
        while let presented = current.presentedViewController {
            current = presented
        }
        return current
    }

    // MARK: - WKScriptMessageHandler

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "galnexus",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            return
        }

        switch type {
        case "ls_set":
            if let k = body["key"] as? String, let v = body["value"] {
                saveStore.setLocalStorageItem(key: k, value: String(describing: v))
            }
        case "ls_remove":
            if let k = body["key"] as? String {
                saveStore.removeLocalStorageItem(key: k)
            }
        case "ls_clear":
            saveStore.clearLocalStorage()
        case "idb_put":
            if let db = body["db"] as? String,
               let st = body["store"] as? String,
               let k = body["key"] as? String,
               let v = body["value"] {
                saveStore.putIndexedDBItem(database: db, store: st, key: k, value: v)
            }
        case "idb_delete":
            if let db = body["db"] as? String,
               let st = body["store"] as? String,
               let k = body["key"] as? String {
                saveStore.deleteIndexedDBItem(database: db, store: st, key: k)
            }
        case "idb_clear":
            if let db = body["db"] as? String,
               let st = body["store"] as? String {
                saveStore.clearIndexedDBStore(database: db, store: st)
            }
        case "text_hook":
            let speaker = body["speaker"] as? String ?? ""
            let text = body["text"] as? String ?? ""
            Task { @MainActor in
                coreBridge.publishDialogueHook(speaker: speaker, text: text)
            }
        default:
            break
        }
    }
}
