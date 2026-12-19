import GalCoreABI
import SwiftUI
import UIKit

public struct NativePointerSurface: UIViewRepresentable {
    public let gestureConfig: GestureConfig
    public let onPointer: (gal_input_type_t, CGFloat, CGFloat) -> Void
    public let onGesture: (TouchDispatcherEvent) -> Void

    public init(
        gestureConfig: GestureConfig,
        onPointer: @escaping (gal_input_type_t, CGFloat, CGFloat) -> Void,
        onGesture: @escaping (TouchDispatcherEvent) -> Void
    ) {
        self.gestureConfig = gestureConfig
        self.onPointer = onPointer
        self.onGesture = onGesture
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onPointer: onPointer, onGesture: onGesture)
    }

    public func makeUIView(context: Context) -> PointerTrackingUIView {
        let v = PointerTrackingUIView()
        v.backgroundColor = .clear
        v.isMultipleTouchEnabled = true
        v.onPointer = { type, nx, ny in
            context.coordinator.onPointer(type, nx, ny)
        }
        context.coordinator.attachGestures(to: v, config: gestureConfig)
        return v
    }

    public func updateUIView(_ uiView: PointerTrackingUIView, context: Context) {
        context.coordinator.onPointer = onPointer
        context.coordinator.onGesture = onGesture
        uiView.onPointer = { type, nx, ny in
            context.coordinator.onPointer(type, nx, ny)
        }
        context.coordinator.gestureController?.updateConfig(gestureConfig)
    }

    public static func dismantleUIView(_ uiView: PointerTrackingUIView, coordinator: Coordinator) {
        _ = uiView
        coordinator.gestureController?.detach()
        coordinator.gestureController = nil
    }

    public final class Coordinator {
        var onPointer: (gal_input_type_t, CGFloat, CGFloat) -> Void
        var onGesture: (TouchDispatcherEvent) -> Void
        var gestureController: WebTouchGestureController?

        init(
            onPointer: @escaping (gal_input_type_t, CGFloat, CGFloat) -> Void,
            onGesture: @escaping (TouchDispatcherEvent) -> Void
        ) {
            self.onPointer = onPointer
            self.onGesture = onGesture
        }

        func attachGestures(to view: UIView, config: GestureConfig) {
            gestureController = WebTouchGestureController(targetView: view, config: config) { [weak self] event in
                self?.onGesture(event)
            }
        }
    }

    public final class PointerTrackingUIView: UIView {
        var onPointer: ((gal_input_type_t, CGFloat, CGFloat) -> Void)?

        public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard touches.count == 1, (event?.allTouches?.count ?? 1) == 1, let touch = touches.first else { return }
            let pt = touch.location(in: self)
            let nx = bounds.width > 0 ? pt.x / bounds.width : 0.5
            let ny = bounds.height > 0 ? pt.y / bounds.height : 0.5
            onPointer?(GAL_INPUT_POINTER_DOWN, nx, ny)
        }

        public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard touches.count == 1, (event?.allTouches?.count ?? 1) == 1, let touch = touches.first else { return }
            let pt = touch.location(in: self)
            let nx = bounds.width > 0 ? pt.x / bounds.width : 0.5
            let ny = bounds.height > 0 ? pt.y / bounds.height : 0.5
            onPointer?(GAL_INPUT_POINTER_MOVE, nx, ny)
        }

        public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = touches.first else { return }
            let pt = touch.location(in: self)
            let nx = bounds.width > 0 ? pt.x / bounds.width : 0.5
            let ny = bounds.height > 0 ? pt.y / bounds.height : 0.5
            onPointer?(GAL_INPUT_POINTER_UP, nx, ny)
        }

        public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            touchesEnded(touches, with: event)
        }
    }
}

public struct ActiveNativeGameRunnerView: View {
    public let game: GameEntry
    public let library: GameLibraryStore
    @ObservedObject public var jitManager: GalJITManager
    @ObservedObject public var coreBridge: GalCoreBridge
    @ObservedObject public var memoryManager: MemoryBudgetManager
    public let onExit: () -> Void

    @StateObject private var coordinator: NativeCoreSessionCoordinator
    @State private var gestureConfig: GestureConfig
    @State private var isHUDExpanded = false
    @State private var isAutoActive = false
    @State private var isSkipActive = false
    @State private var textHookEnabled = true
    @State private var showBacklogSheet = false
    @State private var showSaveSlotsSheet = false
    @State private var showEmulatorSettingsSheet = false
    @State private var isEditingLayout = false
    @EnvironmentObject private var controllerManager: PhysicalControllerManager

    public init(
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
        self._coordinator = StateObject(
            wrappedValue: NativeCoreSessionCoordinator(
                game: game,
                library: library,
                jitManager: jitManager,
                coreBridge: coreBridge,
                encodingService: encodingService,
                memoryManager: memoryManager
            )
        )
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            let renderStack = ZStack {
                GalMetalViewportView(
                    coreHandleProvider: { coordinator.currentHandle() },
                    aspectMode: gestureConfig.emulatorProfile.aspectRatioMode,
                    onMetalLayerReady: { layerPtr in
                        coordinator.setMetalLayer(layerPtr)
                    }
                )
                DisplayFilterOverlay(filter: gestureConfig.emulatorProfile.visualFilterMode)
                NativePointerSurface(
                    gestureConfig: gestureConfig,
                    onPointer: { type, nx, ny in
                        coordinator.sendNormalizedPointer(type: type, nx: nx, ny: ny)
                    },
                    onGesture: { event in
                        handleGesture(event)
                    }
                )
            }

            if gestureConfig.respectSafeArea {
                renderStack
            } else {
                renderStack.ignoresSafeArea()
            }

            if gestureConfig.showVirtualPad || isEditingLayout {
                AnimeGamepadOverlay(
                    profile: $gestureConfig.emulatorProfile,
                    isEditingLayout: $isEditingLayout,
                    callbacks: makeControlCallbacks()
                )
            }

            if gestureConfig.emulatorProfile.showFPSOverlay {
                VStack {
                    HStack {
                        Spacer()
                        EmulatorPerformanceBadgeView(
                            fps: coordinator.currentFPS,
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

            FloatingControlBar(
                isExpanded: $isHUDExpanded,
                gestureConfig: $gestureConfig,
                jitBadgeText: jitManager.badgeText,
                jitEnabled: jitManager.effectiveJITEnabled(for: game.jitOverride),
                isAutoActive: isAutoActive,
                isSkipActive: isSkipActive,
                textHookEnabled: textHookEnabled,
                latestDialogue: coreBridge.latestDialogue,
                saveButtonTitle: "快存",
                speedLabel: gestureConfig.emulatorProfile.emulationSpeed.displayLabel,
                controllerConnected: controllerManager.isConnected,
                onConfirm: { coordinator.sendAction(GAL_ACTION_CONFIRM) },
                onCancel: { coordinator.sendAction(GAL_ACTION_CANCEL_MENU) },
                onToggleAuto: {
                    isAutoActive.toggle()
                    coordinator.sendAction(GAL_ACTION_AUTO_TOGGLE)
                },
                onToggleSkip: {
                    isSkipActive.toggle()
                    coordinator.sendAction(isSkipActive ? GAL_ACTION_SKIP_HOLD_START : GAL_ACTION_SKIP_HOLD_END)
                },
                onBacklog: { showBacklogSheet = true },
                onForceSkipVideo: {
                    coordinator.sendAction(GAL_ACTION_FORCE_SKIP_VIDEO)
                    coordinator.showToast("已发送跳过动画指令")
                },
                onFlushSaves: {
                    coordinator.quickSave()
                },
                onQuickLoad: {
                    coordinator.quickLoad()
                },
                onOpenSaveSlots: {
                    showSaveSlotsSheet = true
                },
                onCycleSpeed: {
                    cycleSpeed()
                },
                onOpenEmulatorSettings: {
                    showEmulatorSettingsSheet = true
                },
                onToggleLayoutEdit: {
                    gestureConfig.showVirtualPad = true
                    isEditingLayout.toggle()
                    isHUDExpanded = false
                },
                onScreenshot: {
                    coordinator.captureScreenshot()
                },
                onToggleTextHook: {
                    textHookEnabled.toggle()
                    coordinator.setTextHookEnabled(textHookEnabled)
                },
                onExitGame: {
                    coordinator.cleanup()
                    onExit()
                }
            )

            if coordinator.isStarting {
                AnimeGlassCard {
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(AnimeColors.sakuraPink)
                            .scaleEffect(1.3)
                        Text("正在启动原生引擎核心…")
                            .font(AnimeFont.bodyBold)
                            .foregroundColor(AnimeColors.textPrimary)
                    }
                }
                .frame(maxHeight: .infinity)
            }

            if let err = coordinator.loadError {
                AnimeGlassCard(padding: 24) {
                    VStack(spacing: 16) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 44))
                            .foregroundColor(AnimeColors.amberStar)
                        Text("原生引擎加载失败")
                            .font(AnimeFont.sectionTitle)
                            .foregroundColor(AnimeColors.textPrimary)
                        Text(err)
                            .font(AnimeFont.body)
                            .foregroundColor(AnimeColors.textSecondary)
                            .multilineTextAlignment(.center)
                        Button("退出返回") {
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
            AppOrientationController.shared.orientationLock = gestureConfig.orientationLock
            coordinator.emulationSpeed = gestureConfig.emulatorProfile.emulationSpeed
            controllerManager.bindSession(
                profileProvider: { gestureConfig.emulatorProfile },
                callbacks: makeControlCallbacks()
            )
        }
        .onChange(of: gestureConfig) { updated in
            library.updateGame(id: game.id) { $0.gestureProfile = updated }
            AppOrientationController.shared.orientationLock = updated.orientationLock
            coordinator.emulationSpeed = updated.emulatorProfile.emulationSpeed
        }
        .onDisappear {
            controllerManager.unbindSession()
            coordinator.cleanup()
        }
        .sheet(isPresented: $showSaveSlotsSheet) {
            SaveStateDrawerSheet(
                slotsProvider: { coordinator.listSaveSlots() },
                onSaveSlot: { coordinator.saveState(slot: $0) },
                onLoadSlot: { coordinator.loadState(slot: $0) },
                onDeleteSlot: { coordinator.deleteSaveSlot(slot: $0) }
            )
        }
        .sheet(isPresented: $showEmulatorSettingsSheet) {
            EmulatorSettingsSheet(
                gestureConfig: $gestureConfig,
                controllerName: controllerManager.connectedControllerName,
                onEnterLayoutEdit: {
                    isEditingLayout = true
                    isHUDExpanded = false
                }
            )
        }
        .sheet(isPresented: $showBacklogSheet) {
            NavigationStack {
                List(coreBridge.dialogueHistory.reversed()) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        if !item.speaker.isEmpty {
                            Text(item.speaker)
                                .font(AnimeFont.badge)
                                .foregroundColor(AnimeColors.sakuraPink)
                        }
                        Text(item.text)
                            .font(AnimeFont.body)
                    }
                }
                .navigationTitle("文本 Hook 履历")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭") { showBacklogSheet = false }
                    }
                }
            }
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
                    coordinator.emulationSpeed = next
                    coordinator.showToast("运行速度：\(next.displayLabel)")
                })
            },
            onBindingRelease: { binding in
                coordinator.handleEmulatorBindingRelease(binding)
            }
        )
    }

    private func cycleSpeed() {
        let next = gestureConfig.emulatorProfile.emulationSpeed.next()
        gestureConfig.emulatorProfile.emulationSpeed = next
        coordinator.emulationSpeed = next
        coordinator.showToast("运行速度：\(next.displayLabel)")
    }

    private func handleGesture(_ event: TouchDispatcherEvent) {
        switch event {
        case .trigger(let action):
            switch action {
            case .confirm: coordinator.sendAction(GAL_ACTION_CONFIRM)
            case .cancelMenu: coordinator.sendAction(GAL_ACTION_CANCEL_MENU)
            case .backlog:
                coordinator.sendAction(GAL_ACTION_BACKLOG)
                showBacklogSheet = true
            case .hideUIToggle: coordinator.sendAction(GAL_ACTION_HIDE_UI_TOGGLE)
            case .autoToggle:
                isAutoActive.toggle()
                coordinator.sendAction(GAL_ACTION_AUTO_TOGGLE)
            case .screenshot: coordinator.captureScreenshot()
            case .skipHold:
                coordinator.sendAction(GAL_ACTION_SKIP_HOLD_START)
                coordinator.sendAction(GAL_ACTION_SKIP_HOLD_END)
            case .none:
                break
            }
        case .skipHoldChanged(let holding):
            isSkipActive = holding
            coordinator.sendAction(holding ? GAL_ACTION_SKIP_HOLD_START : GAL_ACTION_SKIP_HOLD_END)
        }
    }
}
