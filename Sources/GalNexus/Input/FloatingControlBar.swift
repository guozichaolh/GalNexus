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
    public let onFlushSaves: () -> Void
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
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onToggleAuto: @escaping () -> Void,
        onToggleSkip: @escaping () -> Void,
        onBacklog: @escaping () -> Void,
        onForceSkipVideo: @escaping () -> Void,
        onFlushSaves: @escaping () -> Void,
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
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        self.onToggleAuto = onToggleAuto
        self.onToggleSkip = onToggleSkip
        self.onBacklog = onBacklog
        self.onForceSkipVideo = onForceSkipVideo
        self.onFlushSaves = onFlushSaves
        self.onScreenshot = onScreenshot
        self.onToggleTextHook = onToggleTextHook
        self.onExitGame = onExitGame
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.up.circle.fill" : "slider.horizontal.3")
                        Text(isExpanded ? "收起" : "快捷栏")
                            .font(.caption.bold())
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                }
                .foregroundColor(.white)

                Text(jitBadgeText)
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background((jitEnabled ? Color.green : Color.blue).opacity(0.65), in: Capsule())
                    .foregroundColor(.white)

                Spacer()

                Button(action: onExitGame) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(6)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }

            if isExpanded {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        hudButton("存档同步", icon: "square.and.arrow.down", active: false, action: onFlushSaves)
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
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            }

            if textHookEnabled, let dialogue = latestDialogue {
                VStack(alignment: .leading, spacing: 2) {
                    if !dialogue.speaker.isEmpty {
                        Text(dialogue.speaker)
                            .font(.caption2.bold())
                            .foregroundColor(.cyan)
                    }
                    Text(dialogue.text)
                        .font(.caption)
                        .foregroundColor(.white)
                        .lineLimit(2)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private func hudButton(_ title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundColor(.white)
            .frame(minWidth: 50, minHeight: 42)
            .padding(.horizontal, 6)
            .background((active ? Color.accentColor : Color.white.opacity(0.14)), in: RoundedRectangle(cornerRadius: 10))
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
