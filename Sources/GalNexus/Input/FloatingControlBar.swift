import SwiftUI

public struct FloatingControlBar: View {
    @Binding public var isExpanded: Bool
    @Binding public var gestureConfig: GestureConfig
    public let jitBadgeText: String
    public let jitEnabled: Bool
    public let isAutoActive: Bool
    public let isSkipActive: Bool
    public let textHookEnabled: Bool
    public let latestDialogue: DialogueHookEvent?

    public let onConfirm: () -> Void
    public let onCancel: () -> Void
    public let onToggleAuto: () -> Void
    public let onToggleSkip: () -> Void
    public let onBacklog: () -> Void
    public let onForceSkipVideo: () -> Void
    public let saveButtonTitle: String
    public let onFlushSaves: () -> Void
    public let onQuickLoad: (() -> Void)?
    public let onOpenSaveSlots: (() -> Void)?
    public let speedLabel: String?
    public let onCycleSpeed: (() -> Void)?
    public let onOpenEmulatorSettings: (() -> Void)?
    public let onToggleLayoutEdit: (() -> Void)?
    public let isPaused: Bool
    public let onTogglePause: (() -> Void)?
    public let onStepFrame: (() -> Void)?
    public let onSoftReset: (() -> Void)?
    public let isTrackpadMode: Bool
    public let onToggleTrackpad: (() -> Void)?
    public let isVirtualKeyboardVisible: Bool
    public let onToggleVirtualKeyboard: (() -> Void)?
    public let onOpenToolsSheet: (() -> Void)?
    public let hookFontSize: Double
    public let hookOverlayOpacity: Double
    public let onTapDialogueHook: (() -> Void)?
    public let controllerConnected: Bool
    public let onScreenshot: () -> Void
    public let onToggleTextHook: () -> Void
    public let onExitGame: () -> Void

    public init(
        isExpanded: Binding<Bool>,
        gestureConfig: Binding<GestureConfig>,
        jitBadgeText: String,
        jitEnabled: Bool,
        isAutoActive: Bool,
        isSkipActive: Bool,
        textHookEnabled: Bool,
        latestDialogue: DialogueHookEvent?,
        saveButtonTitle: String = "存档同步",
        speedLabel: String? = nil,
        controllerConnected: Bool = false,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onToggleAuto: @escaping () -> Void,
        onToggleSkip: @escaping () -> Void,
        onBacklog: @escaping () -> Void,
        onForceSkipVideo: @escaping () -> Void,
        onFlushSaves: @escaping () -> Void,
        onQuickLoad: (() -> Void)? = nil,
        onOpenSaveSlots: (() -> Void)? = nil,
        onCycleSpeed: (() -> Void)? = nil,
        onOpenEmulatorSettings: (() -> Void)? = nil,
        onToggleLayoutEdit: (() -> Void)? = nil,
        isPaused: Bool = false,
        onTogglePause: (() -> Void)? = nil,
        onStepFrame: (() -> Void)? = nil,
        onSoftReset: (() -> Void)? = nil,
        isTrackpadMode: Bool = false,
        onToggleTrackpad: (() -> Void)? = nil,
        isVirtualKeyboardVisible: Bool = false,
        onToggleVirtualKeyboard: (() -> Void)? = nil,
        onOpenToolsSheet: (() -> Void)? = nil,
        hookFontSize: Double = 15.0,
        hookOverlayOpacity: Double = 0.88,
        onTapDialogueHook: (() -> Void)? = nil,
        onScreenshot: @escaping () -> Void,
        onToggleTextHook: @escaping () -> Void,
        onExitGame: @escaping () -> Void
    ) {
        self._isExpanded = isExpanded
        self._gestureConfig = gestureConfig
        self.jitBadgeText = jitBadgeText
        self.jitEnabled = jitEnabled
        self.isAutoActive = isAutoActive
        self.isSkipActive = isSkipActive
        self.textHookEnabled = textHookEnabled
        self.latestDialogue = latestDialogue
        self.saveButtonTitle = saveButtonTitle
        self.speedLabel = speedLabel
        self.controllerConnected = controllerConnected
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        self.onToggleAuto = onToggleAuto
        self.onToggleSkip = onToggleSkip
        self.onBacklog = onBacklog
        self.onForceSkipVideo = onForceSkipVideo
        self.onFlushSaves = onFlushSaves
        self.onQuickLoad = onQuickLoad
        self.onOpenSaveSlots = onOpenSaveSlots
        self.onCycleSpeed = onCycleSpeed
        self.onOpenEmulatorSettings = onOpenEmulatorSettings
        self.onToggleLayoutEdit = onToggleLayoutEdit
        self.isPaused = isPaused
        self.onTogglePause = onTogglePause
        self.onStepFrame = onStepFrame
        self.onSoftReset = onSoftReset
        self.isTrackpadMode = isTrackpadMode
        self.onToggleTrackpad = onToggleTrackpad
        self.isVirtualKeyboardVisible = isVirtualKeyboardVisible
        self.onToggleVirtualKeyboard = onToggleVirtualKeyboard
        self.onOpenToolsSheet = onOpenToolsSheet
        self.hookFontSize = hookFontSize
        self.hookOverlayOpacity = hookOverlayOpacity
        self.onTapDialogueHook = onTapDialogueHook
        self.onScreenshot = onScreenshot
        self.onToggleTextHook = onToggleTextHook
        self.onExitGame = onExitGame
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GalGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            isExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: isExpanded ? "chevron.up" : "slider.horizontal.3")
                                .font(.system(size: 15, weight: .semibold))
                            Text(isExpanded ? "收起" : "快捷栏")
                                .font(AnimeFont.badge)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .foregroundColor(.white)
                        .galLiquidGlass(in: Capsule(), interactive: true)
                    }

                    Text(jitBadgeText)
                        .font(AnimeFont.badge)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .foregroundColor(.white)
                        .galLiquidGlass(
                            in: Capsule(),
                            tint: jitEnabled ? AnimeColors.mintEmerald : AnimeColors.skyCyan
                        )

                    if controllerConnected {
                        Image(systemName: "gamecontroller.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(9)
                            .galLiquidGlass(in: Circle(), tint: AnimeThemeManager.shared.accentPrimary)
                    }

                    Spacer()

                    Button(action: onExitGame) {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .padding(10)
                            .galLiquidGlass(in: Circle(), interactive: true)
                    }
                }
            }

            if isExpanded {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        hudButton(saveButtonTitle, icon: "square.and.arrow.down", active: false, action: onFlushSaves)
                        if let onQuickLoad {
                            hudButton("快读", icon: "square.and.arrow.up", active: false, action: onQuickLoad)
                        }
                        if let onOpenSaveSlots {
                            hudButton("存档槽", icon: "rectangle.stack.fill", active: false, action: onOpenSaveSlots)
                        }
                        if let onCycleSpeed, let speedLabel {
                            hudButton(speedLabel, icon: "gauge.with.needle.fill", active: speedLabel != "1.0x", action: onCycleSpeed)
                        }
                        if let onTogglePause {
                            hudButton(isPaused ? "继续" : "暂停", icon: isPaused ? "play.fill" : "pause.fill", active: isPaused, action: onTogglePause)
                        }
                        if let onStepFrame, isPaused {
                            hudButton("单帧", icon: "forward.frame.fill", active: false, action: onStepFrame)
                        }
                        if let onToggleTrackpad {
                            hudButton("鼠标", icon: "computermouse.fill", active: isTrackpadMode, action: onToggleTrackpad)
                        }
                        if let onToggleVirtualKeyboard {
                            hudButton("键盘", icon: "keyboard.fill", active: isVirtualKeyboardVisible, action: onToggleVirtualKeyboard)
                        }
                        if let onOpenToolsSheet {
                            hudButton("工具箱", icon: "wrench.and.screwdriver.fill", active: false, action: onOpenToolsSheet)
                        }
                        if let onSoftReset {
                            hudButton("软重启", icon: "arrow.triangle.2.circlepath", active: false, action: onSoftReset)
                        }
                        if let onOpenEmulatorSettings {
                            hudButton("设置", icon: "slider.horizontal.3", active: false, action: onOpenEmulatorSettings)
                        }
                        if let onToggleLayoutEdit {
                            hudButton("排版", icon: "hand.draw.fill", active: false, action: onToggleLayoutEdit)
                        }
                        hudButton("自动", icon: "play.circle", active: isAutoActive, action: onToggleAuto)
                        hudButton("快进", icon: "forward.fill", active: isSkipActive, action: onToggleSkip)
                        hudButton("履历", icon: "text.bubble", active: false, action: onBacklog)
                        hudButton("跳视频", icon: "forward.end.alt.fill", active: false, action: onForceSkipVideo)
                        hudButton("右键", icon: "escape", active: false, action: onCancel)
                        hudButton("虚拟键", icon: "gamecontroller", active: gestureConfig.showVirtualPad) {
                            gestureConfig.showVirtualPad.toggle()
                        }
                        hudButton("安全区", icon: "iphone", active: gestureConfig.respectSafeArea) {
                            gestureConfig.respectSafeArea.toggle()
                        }
                        hudButton(gestureConfig.orientationLock.displayName, icon: "rotate.right", active: gestureConfig.orientationLock != .auto) {
                            cycleOrientation()
                        }
                        hudButton("Hook", icon: "captions.bubble", active: textHookEnabled, action: onToggleTextHook)
                        hudButton("截图", icon: "camera", active: false, action: onScreenshot)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .galLiquidGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }

            if textHookEnabled, let dialogue = latestDialogue {
                VStack(alignment: .leading, spacing: 4) {
                    if !dialogue.speaker.isEmpty {
                        Text(dialogue.speaker)
                            .font(AnimeFont.badge)
                            .foregroundColor(AnimeThemeManager.shared.accentPrimary)
                    }
                    Text(dialogue.text)
                        .font(.system(size: CGFloat(min(max(hookFontSize, 12.0), 26.0)), weight: .medium, design: .default))
                        .foregroundColor(.white)
                        .lineLimit(3)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .galLiquidGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .opacity(min(max(hookOverlayOpacity, 0.35), 1.0))
                .onTapGesture {
                    onTapDialogueHook?()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private func hudButton(_ title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                Text(title)
                    .font(AnimeFont.badge)
            }
            .foregroundColor(.white)
            .frame(minWidth: 64, minHeight: 54)
            .padding(.horizontal, 8)
            .background((active ? AnimeColors.sakuraPink : Color.white.opacity(0.16)), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func cycleOrientation() {
        switch gestureConfig.orientationLock {
        case .auto: gestureConfig.orientationLock = .landscape
        case .landscape: gestureConfig.orientationLock = .portrait
        case .portrait: gestureConfig.orientationLock = .auto
        }
    }
}
