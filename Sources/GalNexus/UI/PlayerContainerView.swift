import SwiftUI

public struct PlayerContainerView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: GameLibraryStore
    @EnvironmentObject private var jitManager: GalJITManager
    @EnvironmentObject private var coreBridge: GalCoreBridge
    @EnvironmentObject private var encodingService: EncodingService
    @EnvironmentObject private var memoryManager: MemoryBudgetManager

    public let gameID: UUID

    @State private var showConfigSheet = false

    public init(gameID: UUID) {
        self.gameID = gameID
    }

    private var game: GameEntry? {
        library.games.first(where: { $0.id == gameID })
    }

    public var body: some View {
        Group {
            if let game {
                if game.effectiveEngine.isPlayableInCurrentBuild {
                    if game.effectiveEngine.camp == .campA {
                        ActiveWebGameRunnerView(
                            game: game,
                            library: library,
                            jitManager: jitManager,
                            coreBridge: coreBridge,
                            encodingService: encodingService,
                            memoryManager: memoryManager,
                            onExit: {
                                memoryManager.releaseActiveArena()
                                AppOrientationController.shared.orientationLock = .auto
                                dismiss()
                            }
                        )
                    } else {
                        ActiveNativeGameRunnerView(
                            game: game,
                            library: library,
                            jitManager: jitManager,
                            coreBridge: coreBridge,
                            encodingService: encodingService,
                            memoryManager: memoryManager,
                            onExit: {
                                memoryManager.releaseActiveArena()
                                AppOrientationController.shared.orientationLock = .auto
                                dismiss()
                            }
                        )
                    }
                } else {
                    UnsupportedPhaseView(
                        game: game,
                        onOpenSettings: { showConfigSheet = true },
                        onDismiss: { dismiss() }
                    )
                    .sheet(isPresented: $showConfigSheet) {
                        GameDetailConfigSheet(gameID: game.id)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Text("游戏条目不存在")
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private struct ActiveWebGameRunnerView: View {
    let game: GameEntry
    let library: GameLibraryStore
    @ObservedObject var jitManager: GalJITManager
    @ObservedObject var coreBridge: GalCoreBridge
    @ObservedObject var memoryManager: MemoryBudgetManager
    let onExit: () -> Void

    @StateObject private var coordinator: WebGameSessionCoordinator
    @State private var gestureConfig: GestureConfig
    @State private var isHUDExpanded = false
    @State private var isAutoActive = false
    @State private var isSkipActive = false
    @State private var textHookEnabled = true
    @State private var showBacklogSheet = false
    @State private var showSaveSlotsSheet = false
    @State private var showEmulatorSettingsSheet = false
    @State private var showToolsSheet = false
    @State private var showVirtualKeyboard = false
    @State private var isEditingLayout = false
    @EnvironmentObject private var controllerManager: PhysicalControllerManager
    @EnvironmentObject private var keyboardBridge: HardwareKeyboardBridge

    init(
        game: GameEntry,
        library: GameLibraryStore,
        jitManager: GalJITManager,
        coreBridge: GalCoreBridge,
        encodingService: EncodingService,
        memoryManager: MemoryBudgetManager,
        onExit: @escaping () -> Void
    ) {
        self.game = game
        self.library = library
        self.jitManager = jitManager
        self.coreBridge = coreBridge
        self.memoryManager = memoryManager
        self.onExit = onExit
        self._gestureConfig = State(initialValue: game.gestureProfile)

        let bridgeRef = coreBridge
        let coordHolder = Box<WebGameSessionCoordinator?>(nil)
        let coord = WebGameSessionCoordinator(
            game: game,
            library: library,
            coreBridge: bridgeRef,
            encodingService: encodingService,
            memoryManager: memoryManager
        ) { event in
            Task { @MainActor in
                guard let c = coordHolder.value else { return }
                switch event {
                case .trigger(let action):
                    switch action {
                    case .confirm: c.dispatchAction("confirm")
                    case .cancelMenu: c.dispatchAction("cancel")
                    case .backlog: c.dispatchAction("backlog")
                    case .hideUIToggle: c.dispatchAction("hide_ui")
                    case .autoToggle: c.dispatchAction("auto_toggle")
                    case .screenshot: c.captureScreenshot()
                    case .skipHold:
                        c.dispatchAction("skip_hold_start")
                        c.dispatchAction("skip_hold_end")
                    case .none:
                        break
                    }
                case .skipHoldChanged(let holding):
                    c.dispatchAction(holding ? "skip_hold_start" : "skip_hold_end")
                }
            }
        }
        coordHolder.value = coord
        self._coordinator = StateObject(wrappedValue: coord)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            let webContent = ZStack {
                WebPlayerRepresentable(
                    coordinator: coordinator,
                    gestureConfig: gestureConfig,
                    textHookEnabled: textHookEnabled
                )
                DisplayFilterOverlay(filter: gestureConfig.emulatorProfile.visualFilterMode)
                if gestureConfig.emulatorProfile.touchControlMode == .trackpadMouse {
                    TrackpadCursorOverlay(
                        sensitivity: gestureConfig.emulatorProfile.trackpadSensitivity,
                        hapticsEnabled: gestureConfig.emulatorProfile.hapticFeedbackEnabled,
                        onPointerEvent: { _, _, _, _ in },
                        onClickAt: { nx, ny, right in
                            coordinator.sendNormalizedPointerClick(nx: nx, ny: ny, rightButton: right)
                        }
                    )
                }
            }

            let webLayer = Group {
                switch gestureConfig.emulatorProfile.aspectRatioMode {
                case .fit, .fill:
                    webContent
                case .fourByThree:
                    webContent.aspectRatio(4.0 / 3.0, contentMode: .fit)
                case .sixteenByNine:
                    webContent.aspectRatio(16.0 / 9.0, contentMode: .fit)
                }
            }

            if gestureConfig.respectSafeArea {
                webLayer
            } else {
                webLayer.ignoresSafeArea()
            }

            if gestureConfig.showVirtualPad || isEditingLayout {
                AnimeGamepadOverlay(
                    profile: $gestureConfig.emulatorProfile,
                    isEditingLayout: $isEditingLayout,
                    callbacks: makeControlCallbacks(),
                    onExecuteMacro: { coordinator.executeMacro($0) }
                )
            }

            if gestureConfig.emulatorProfile.screenDimOverlayOpacity > 0.005 {
                Color.black
                    .opacity(min(max(gestureConfig.emulatorProfile.screenDimOverlayOpacity, 0.0), 0.75))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            if gestureConfig.emulatorProfile.showFPSOverlay {
                VStack {
                    HStack {
                        Spacer()
                        EmulatorPerformanceBadgeView(
                            fps: 60.0 * gestureConfig.emulatorProfile.emulationSpeed.rawValue,
                            speed: gestureConfig.emulatorProfile.emulationSpeed,
                            availableMemoryMB: memoryManager.availableMemoryMB,
                            controllerConnected: controllerManager.isConnected
                        )
                    }
                    .padding(.top, 54)
                    .padding(.trailing, 14)
                    Spacer()
                }
            }

            if showVirtualKeyboard {
                VStack {
                    Spacer()
                    VirtualKeyboardOverlay(
                        hapticsEnabled: gestureConfig.emulatorProfile.hapticFeedbackEnabled,
                        onKeyDown: { coordinator.sendVirtualKey(isDown: true, spec: $0) },
                        onKeyUp: { coordinator.sendVirtualKey(isDown: false, spec: $0) },
                        onClose: { showVirtualKeyboard = false }
                    )
                }
            }

            if coordinator.isPaused {
                VStack {
                    Spacer()
                    HStack(spacing: 12) {
                        Label("已暂停", systemImage: "pause.circle.fill")
                            .font(AnimeFont.bodyBold)
                            .foregroundColor(AnimeColors.amberStar)
                        Button("继续") { coordinator.setPaused(false) }
                            .buttonStyle(.borderedProminent)
                            .tint(AnimeColors.mintEmerald)
                            .font(AnimeFont.badge)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(AnimeColors.cardSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(AnimeColors.amberStar.opacity(0.6), lineWidth: 1))
                    .padding(.bottom, showVirtualKeyboard ? 230 : 88)
                }
            }

            FloatingControlBar(
                isExpanded: $isHUDExpanded,
                gestureConfig: $gestureConfig,
                jitBadgeText: jitManager.badgeText,
                jitEnabled: jitManager.effectiveJITEnabled(for: game.jitOverride),
                isAutoActive: isAutoActive,
                isSkipActive: isSkipActive,
                textHookEnabled: textHookEnabled,
                latestDialogue: coreBridge.latestDialogue,
                speedLabel: gestureConfig.emulatorProfile.emulationSpeed.displayLabel,
                controllerConnected: controllerManager.isConnected,
                onConfirm: { coordinator.dispatchAction("confirm") },
                onCancel: { coordinator.dispatchAction("cancel") },
                onToggleAuto: {
                    isAutoActive.toggle()
                    coordinator.dispatchAction("auto_toggle")
                },
                onToggleSkip: {
                    isSkipActive.toggle()
                    coordinator.dispatchAction(isSkipActive ? "skip_hold_start" : "skip_hold_end")
                },
                onBacklog: { showBacklogSheet = true },
                onForceSkipVideo: {
                    coordinator.dispatchAction("force_skip_video")
                    coordinator.showToast("已发送强制跳过视频指令")
                },
                onFlushSaves: { coordinator.flushStorage() },
                onOpenSaveSlots: { showSaveSlotsSheet = true },
                onCycleSpeed: {
                    let next = gestureConfig.emulatorProfile.emulationSpeed.next()
                    gestureConfig.emulatorProfile.emulationSpeed = next
                    coordinator.setEmulationSpeed(next)
                    coordinator.showToast("运行速度：\(next.displayLabel)")
                },
                onOpenEmulatorSettings: { showEmulatorSettingsSheet = true },
                onToggleLayoutEdit: {
                    gestureConfig.showVirtualPad = true
                    isEditingLayout.toggle()
                    isHUDExpanded = false
                },
                isPaused: coordinator.isPaused,
                onTogglePause: { coordinator.togglePause() },
                onSoftReset: { coordinator.softReset() },
                isTrackpadMode: gestureConfig.emulatorProfile.touchControlMode == .trackpadMouse,
                onToggleTrackpad: {
                    gestureConfig.emulatorProfile.touchControlMode =
                        (gestureConfig.emulatorProfile.touchControlMode == .trackpadMouse) ? .directTouch : .trackpadMouse
                },
                isVirtualKeyboardVisible: showVirtualKeyboard,
                onToggleVirtualKeyboard: {
                    showVirtualKeyboard.toggle()
                    isHUDExpanded = false
                },
                onOpenToolsSheet: { showToolsSheet = true },
                hookFontSize: gestureConfig.emulatorProfile.hookFontSize,
                hookOverlayOpacity: gestureConfig.emulatorProfile.hookOverlayOpacity,
                onTapDialogueHook: { showBacklogSheet = true },
                onScreenshot: { coordinator.captureScreenshot() },
                onToggleTextHook: {
                    textHookEnabled.toggle()
                    coordinator.setTextHookEnabled(textHookEnabled)
                },
                onExitGame: {
                    coordinator.dispatchAction("flush_storage")
                    coordinator.cleanup()
                    onExit()
                }
            )

            if coordinator.isLoading {
                ProgressView("正在加载本地游戏服务器…")
                    .padding()
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .frame(maxHeight: .infinity)
            }

            if let err = coordinator.loadError {
                AnimeGlassCard(padding: 24) {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 40))
                            .foregroundColor(AnimeColors.amberStar)
                        Text("游戏加载失败")
                            .font(AnimeFont.sectionTitle)
                            .foregroundColor(AnimeColors.textPrimary)
                        Text(err)
                            .font(AnimeFont.body)
                            .foregroundColor(AnimeColors.textSecondary)
                            .multilineTextAlignment(.center)
                        Button("退出") {
                            coordinator.cleanup()
                            onExit()
                        }
                        .buttonStyle(AnimePrimaryButtonStyle())
                    }
                }
                .padding(.horizontal, 24)
                .frame(maxHeight: .infinity)
            }

            if let toast = coordinator.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(AnimeFont.bodyBold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(AnimeColors.cardSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(AnimeColors.sakuraPink.opacity(0.6), lineWidth: 1))
                        .padding(.bottom, 32)
                }
            }
        }
        .statusBarHidden(true)
        .onAppear {
            coreBridge.clearDialogueHistory()
            UIApplication.shared.isIdleTimerDisabled = gestureConfig.emulatorProfile.preventAutoLock
            memoryManager.acquireArena(.tier1NativeOrWeb)
            jitManager.refreshStatus(reason: .preGameLaunch)
            AppOrientationController.shared.orientationLock = gestureConfig.orientationLock
            coordinator.applyProfile(gestureConfig.emulatorProfile)
            controllerManager.bindSession(
                profileProvider: { gestureConfig.emulatorProfile },
                callbacks: makeControlCallbacks()
            )
            keyboardBridge.bindSession(
                onKeyDown: { coordinator.sendVirtualKey(isDown: true, spec: $0) },
                onKeyUp: { coordinator.sendVirtualKey(isDown: false, spec: $0) },
                onShortcut: { shortcut in
                    switch shortcut {
                    case .quickSave: coordinator.saveState(slot: 0)
                    case .quickLoad: coordinator.loadState(slot: 0)
                    case .togglePause: coordinator.togglePause()
                    case .captureScreenshot: coordinator.captureScreenshot()
                    }
                }
            )
        }
        .onChange(of: gestureConfig) { updated in
            library.updateGame(id: game.id) { $0.gestureProfile = updated }
            UIApplication.shared.isIdleTimerDisabled = updated.emulatorProfile.preventAutoLock
            AppOrientationController.shared.orientationLock = updated.orientationLock
            coordinator.applyProfile(updated.emulatorProfile)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            keyboardBridge.unbindSession()
            controllerManager.unbindSession()
            coordinator.cleanup()
            memoryManager.releaseActiveArena()
        }
        .sheet(isPresented: $showSaveSlotsSheet) {
            SaveStateDrawerSheet(
                title: "Web 存档槽位 (Slot 0–5)",
                slotsProvider: { coordinator.listSaveSlots() },
                onSaveSlot: { coordinator.saveState(slot: $0) },
                onLoadSlot: { coordinator.loadState(slot: $0) },
                onDeleteSlot: { coordinator.deleteSaveSlot(slot: $0) },
                onExportSlotURL: { coordinator.exportSlotFileURL(slot: $0) },
                onImportSlotURL: { coordinator.importSlotFile(from: $0, to: $1) },
                canUndoSlot: { coordinator.canUndoSlot($0) },
                onUndoSlot: { coordinator.undoSlotOverwrite(slot: $0) }
            )
        }
        .sheet(isPresented: $showEmulatorSettingsSheet) {
            EmulatorSettingsSheet(
                gestureConfig: $gestureConfig,
                controllerName: controllerManager.connectedControllerName,
                keyboardConnected: keyboardBridge.isConnected,
                onEnterLayoutEdit: {
                    isEditingLayout = true
                    isHUDExpanded = false
                },
                onSaveAsGlobalDefault: {
                    library.saveGlobalDefaultEmulatorProfile(gestureConfig.emulatorProfile)
                    coordinator.showToast("已保存为全局默认配置")
                }
            )
        }
        .sheet(isPresented: $showToolsSheet) {
            CheatAndToolsSheet(
                macros: $gestureConfig.emulatorProfile.customMacros,
                mode: .web(
                    availableMemoryMB: memoryManager.availableMemoryMB,
                    jitText: jitManager.badgeText,
                    onEvaluateJS: { await coordinator.evaluateCheat(js: $0) },
                    onListStorage: { coordinator.listLocalStorageEntries() },
                    onUpdateStorage: { coordinator.updateLocalStorageEntry(key: $0, value: $1) },
                    onPurgeCache: { coordinator.purgeWebCache() },
                    onSoftReset: { coordinator.softReset() }
                ),
                onExecuteMacro: { coordinator.executeMacro($0) }
            )
        }
        .sheet(isPresented: $showBacklogSheet) {
            DialogueBacklogSheet(entries: coreBridge.dialogueHistory)
        }
    }

    private func makeControlCallbacks() -> EmulatorControlCallbacks {
        EmulatorControlCallbacks(
            onKeyDown: { coordinator.sendVirtualKey(isDown: true, spec: $0) },
            onKeyUp: { coordinator.sendVirtualKey(isDown: false, spec: $0) },
            onBindingPress: { binding in
                coordinator.handleEmulatorBindingPress(binding, onToggleSpeed: {
                    let next: EmulationSpeedMultiplier = gestureConfig.emulatorProfile.emulationSpeed == .x1 ? .x2 : .x1
                    gestureConfig.emulatorProfile.emulationSpeed = next
                    coordinator.setEmulationSpeed(next)
                    coordinator.showToast("运行速度：\(next.displayLabel)")
                })
            },
            onBindingRelease: { binding in
                coordinator.handleEmulatorBindingRelease(binding)
            }
        )
    }
}

private final class Box<T> {
    var value: T
    init(_ value: T) { self.value = value }
}

private struct UnsupportedPhaseView: View {
    let game: GameEntry
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView()
                ScrollView {
                    VStack(spacing: 20) {
                        AnimeGlassCard(padding: 24) {
                            VStack(spacing: 16) {
                                Image(systemName: "cpu.fill")
                                    .font(.system(size: 52))
                                    .foregroundColor(AnimeColors.amberStar)

                                Text(game.effectiveEngine.displayName)
                                    .font(AnimeFont.pageTitle)
                                    .foregroundColor(AnimeColors.textPrimary)
                                    .multilineTextAlignment(.center)

                                AnimePillBadge(game.effectiveEngine.targetPhaseLabel, tint: AnimeColors.amberStar)

                                Text("当前已通过引擎嗅探精确识别，对应原生运行时将于 \(game.effectiveEngine.targetPhaseLabel) 接入 GalCoreABI 独立核心。")
                                    .font(AnimeFont.body)
                                    .foregroundColor(AnimeColors.textSecondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                        }

                        AnimeGlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("核心标识：\(game.effectiveEngine.defaultCoreID)")
                                    .font(AnimeFont.mono)
                                    .foregroundColor(AnimeColors.skyCyan)
                                Text("JIT 策略：\(game.effectiveEngine.jitRoleDescription)")
                                    .font(AnimeFont.body)
                                    .foregroundColor(AnimeColors.textSecondary)
                                if !game.detectionEvidence.isEmpty {
                                    Divider()
                                    ForEach(game.detectionEvidence, id: \.self) { ev in
                                        Text("• \(ev)")
                                            .font(AnimeFont.subheadline)
                                            .foregroundColor(AnimeColors.textSecondary)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        HStack(spacing: 14) {
                            Button("手动覆写引擎", action: onOpenSettings)
                                .buttonStyle(.bordered)
                                .font(AnimeFont.bodyBold)
                            Button("返回游戏库", action: onDismiss)
                                .buttonStyle(AnimePrimaryButtonStyle())
                        }
                    }
                    .padding(20)
                }
            }
            .navigationTitle("核心路线图状态")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: onDismiss)
                        .font(AnimeFont.bodyBold)
                }
            }
        }
    }
}
