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

            let webLayer = WebPlayerRepresentable(
                coordinator: coordinator,
                gestureConfig: gestureConfig,
                textHookEnabled: textHookEnabled
            )

            if gestureConfig.respectSafeArea {
                webLayer
            } else {
                webLayer.ignoresSafeArea()
            }

            if gestureConfig.showVirtualPad {
                VirtualGamepadOverlay(
                    onKeyDown: { coordinator.sendVirtualKey(isDown: true, spec: $0) },
                    onKeyUp: { coordinator.sendVirtualKey(isDown: false, spec: $0) }
                )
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
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text("游戏加载失败")
                        .font(.headline)
                    Text(err)
                        .font(.caption)
                        .multilineTextAlignment(.center)
                    Button("退出") {
                        coordinator.cleanup()
                        onExit()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                .frame(maxHeight: .infinity)
            }

            if let toast = coordinator.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.caption.bold())
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.75), in: Capsule())
                        .padding(.bottom, 28)
                }
            }
        }
        .statusBarHidden(true)
        .onAppear {
            memoryManager.acquireArena(.tier1NativeOrWeb)
            jitManager.refreshStatus(reason: .preGameLaunch)
            AppOrientationController.shared.orientationLock = gestureConfig.orientationLock
        }
        .onChange(of: gestureConfig) { updated in
            library.updateGame(id: game.id) { $0.gestureProfile = updated }
            AppOrientationController.shared.orientationLock = updated.orientationLock
        }
        .onDisappear {
            coordinator.cleanup()
            memoryManager.releaseActiveArena()
        }
        .sheet(isPresented: $showBacklogSheet) {
            NavigationStack {
                List(coreBridge.dialogueHistory.reversed()) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        if !item.speaker.isEmpty {
                            Text(item.speaker)
                                .font(.caption.bold())
                                .foregroundColor(.accentColor)
                        }
                        Text(item.text)
                            .font(.body)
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
            VStack(spacing: 18) {
                Spacer()
                Image(systemName: "cpu")
                    .font(.system(size: 56))
                    .foregroundColor(.orange)

                Text(game.effectiveEngine.displayName)
                    .font(.title2.bold())

                Text("当前已通过引擎嗅探识别，目标运行时将于 **\(game.effectiveEngine.targetPhaseLabel)** 接入 GalCoreABI 独立核心。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                VStack(alignment: .leading, spacing: 6) {
                    Text("核心标识：\(game.effectiveEngine.defaultCoreID)")
                        .font(.caption.monospaced())
                    Text("JIT 策略：\(game.effectiveEngine.jitRoleDescription)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if !game.detectionEvidence.isEmpty {
                        Divider()
                        ForEach(game.detectionEvidence, id: \.self) { ev in
                            Text("• \(ev)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 20)

                HStack(spacing: 14) {
                    Button("手动覆写引擎", action: onOpenSettings)
                        .buttonStyle(.bordered)
                    Button("返回游戏库", action: onDismiss)
                        .buttonStyle(.borderedProminent)
                }
                Spacer()
            }
            .navigationTitle("核心路线图状态")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: onDismiss)
                }
            }
        }
    }
}
