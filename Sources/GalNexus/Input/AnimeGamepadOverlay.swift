import SwiftUI
import UIKit

public struct AnimeGamepadOverlay: View {
    @Binding public var profile: EmulatorControlProfile
    @Binding public var isEditingLayout: Bool
    public let callbacks: EmulatorControlCallbacks
    public let onExecuteMacro: ((EmulatorMacro) -> Void)?

    @State private var leftDragDelta: CGSize = .zero
    @State private var rightDragDelta: CGSize = .zero

    public init(
        profile: Binding<EmulatorControlProfile>,
        isEditingLayout: Binding<Bool>,
        callbacks: EmulatorControlCallbacks,
        onExecuteMacro: ((EmulatorMacro) -> Void)? = nil
    ) {
        self._profile = profile
        self._isEditingLayout = isEditingLayout
        self.callbacks = callbacks
        self.onExecuteMacro = onExecuteMacro
    }

    public var body: some View {
        ZStack {
            if isEditingLayout {
                layoutEditGridOverlay
            }

            VStack(spacing: 10) {
                if isEditingLayout {
                    layoutEditorToolbar
                }

                Spacer()

                if profile.showQuickMacroBar && !profile.customMacros.isEmpty && !isEditingLayout {
                    HStack {
                        Spacer()
                        VStack(spacing: 6) {
                            ForEach(profile.customMacros.prefix(4)) { macro in
                                Button {
                                    if profile.hapticFeedbackEnabled {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    }
                                    onExecuteMacro?(macro)
                                } label: {
                                    Text(macro.name)
                                        .font(AnimeFont.badge)
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .background(AnimeColors.cardSurface.opacity(0.88), in: Capsule())
                                        .overlay(Capsule().strokeBorder(AnimeColors.amberStar.opacity(0.6), lineWidth: 1))
                                }
                            }
                        }
                        .padding(.trailing, 14)
                    }
                }

                if profile.showShoulderButtons {
                    let leftShoulderControl: GamepadControlID = profile.leftRightHandSwap ? .btnR : .btnL
                    let rightShoulderControl: GamepadControlID = profile.leftRightHandSwap ? .btnL : .btnR
                    HStack {
                        AnimeMappedKeyButton(
                            control: leftShoulderControl,
                            binding: profile.binding(for: leftShoulderControl),
                            width: 82,
                            height: 40,
                            isCapsule: true,
                            turboEnabled: profile.turboButtons.contains(leftShoulderControl),
                            turboRateHz: profile.turboRateHz,
                            hapticEnabled: profile.hapticFeedbackEnabled,
                            isEditing: isEditingLayout,
                            callbacks: callbacks
                        )
                        Spacer()
                        AnimeMappedKeyButton(
                            control: rightShoulderControl,
                            binding: profile.binding(for: rightShoulderControl),
                            width: 82,
                            height: 40,
                            isCapsule: true,
                            turboEnabled: profile.turboButtons.contains(rightShoulderControl),
                            turboRateHz: profile.turboRateHz,
                            hapticEnabled: profile.hapticFeedbackEnabled,
                            isEditing: isEditingLayout,
                            callbacks: callbacks
                        )
                    }
                    .padding(.horizontal, 22)
                }

                let leftCluster = leftDirectionalCluster
                    .scaleEffect(profile.overlayScale)
                    .offset(
                        x: profile.leftClusterOffset.x + leftDragDelta.width,
                        y: profile.leftClusterOffset.y + leftDragDelta.height
                    )
                    .gesture(isEditingLayout ? leftDragGesture : nil)

                let rightCluster = rightActionCluster
                    .scaleEffect(profile.overlayScale)
                    .offset(
                        x: profile.rightClusterOffset.x + rightDragDelta.width,
                        y: profile.rightClusterOffset.y + rightDragDelta.height
                    )
                    .gesture(isEditingLayout ? rightDragGesture : nil)

                HStack(alignment: .bottom) {
                    if profile.leftRightHandSwap {
                        rightCluster
                    } else {
                        leftCluster
                    }

                    Spacer()

                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            AnimeMappedKeyButton(
                                control: .btnSelect,
                                binding: profile.binding(for: .btnSelect),
                                width: 66,
                                height: 34,
                                isCapsule: true,
                                turboEnabled: profile.turboButtons.contains(.btnSelect),
                                turboRateHz: profile.turboRateHz,
                                hapticEnabled: profile.hapticFeedbackEnabled,
                                isEditing: isEditingLayout,
                                callbacks: callbacks
                            )
                            AnimeMappedKeyButton(
                                control: .btnStart,
                                binding: profile.binding(for: .btnStart),
                                width: 66,
                                height: 34,
                                isCapsule: true,
                                turboEnabled: profile.turboButtons.contains(.btnStart),
                                turboRateHz: profile.turboRateHz,
                                hapticEnabled: profile.hapticFeedbackEnabled,
                                isEditing: isEditingLayout,
                                callbacks: callbacks
                            )
                        }
                    }
                    .padding(.bottom, 10)

                    Spacer()

                    if profile.leftRightHandSwap {
                        leftCluster
                    } else {
                        rightCluster
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
            }
            .opacity(isEditingLayout ? 1.0 : profile.overlayOpacity)
        }
    }

    private var leftDirectionalCluster: some View {
        Group {
            if profile.directionalMode == .analogJoystick {
                AnimeAnalogJoystickView(
                    deadzone: CGFloat(profile.joystickDeadzone),
                    hapticEnabled: profile.hapticFeedbackEnabled,
                    isEditing: isEditingLayout,
                    onKeyDown: callbacks.onKeyDown,
                    onKeyUp: callbacks.onKeyUp
                )
            } else {
                AnimeDirectionalPadView(
                    hapticEnabled: profile.hapticFeedbackEnabled,
                    isEditing: isEditingLayout,
                    onKeyDown: callbacks.onKeyDown,
                    onKeyUp: callbacks.onKeyUp
                )
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(isEditingLayout ? AnimeColors.skyCyan : .clear, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
        )
    }

    private var rightActionCluster: some View {
        let turbo = profile.turboButtons
        let rate = profile.turboRateHz
        let haptic = profile.hapticFeedbackEnabled
        return VStack(spacing: 4) {
            AnimeMappedKeyButton(
                control: .btnX,
                binding: profile.binding(for: .btnX),
                width: 54,
                height: 54,
                isCapsule: false,
                turboEnabled: turbo.contains(.btnX),
                turboRateHz: rate,
                hapticEnabled: haptic,
                isEditing: isEditingLayout,
                callbacks: callbacks
            )
            HStack(spacing: 34) {
                AnimeMappedKeyButton(
                    control: .btnY,
                    binding: profile.binding(for: .btnY),
                    width: 54,
                    height: 54,
                    isCapsule: false,
                    turboEnabled: turbo.contains(.btnY),
                    turboRateHz: rate,
                    hapticEnabled: haptic,
                    isEditing: isEditingLayout,
                    callbacks: callbacks
                )
                AnimeMappedKeyButton(
                    control: .btnA,
                    binding: profile.binding(for: .btnA),
                    width: 54,
                    height: 54,
                    isCapsule: false,
                    turboEnabled: turbo.contains(.btnA),
                    turboRateHz: rate,
                    hapticEnabled: haptic,
                    isEditing: isEditingLayout,
                    callbacks: callbacks
                )
            }
            AnimeMappedKeyButton(
                control: .btnB,
                binding: profile.binding(for: .btnB),
                width: 54,
                height: 54,
                isCapsule: false,
                turboEnabled: turbo.contains(.btnB),
                turboRateHz: rate,
                hapticEnabled: haptic,
                isEditing: isEditingLayout,
                callbacks: callbacks
            )
        }
        .padding(8)
        .background(Color.black.opacity(0.24), in: Circle())
        .overlay(
            Circle()
                .stroke(isEditingLayout ? AnimeColors.sakuraPink : Color.white.opacity(0.18), style: StrokeStyle(lineWidth: isEditingLayout ? 2 : 1, dash: isEditingLayout ? [6, 4] : []))
        )
    }

    private var leftDragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                leftDragDelta = value.translation
            }
            .onEnded { value in
                profile.leftClusterOffset = CGPointCodable(
                    x: min(max(profile.leftClusterOffset.x + value.translation.width, -80), 180),
                    y: min(max(profile.leftClusterOffset.y + value.translation.height, -240), 40)
                )
                leftDragDelta = .zero
            }
    }

    private var rightDragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                rightDragDelta = value.translation
            }
            .onEnded { value in
                profile.rightClusterOffset = CGPointCodable(
                    x: min(max(profile.rightClusterOffset.x + value.translation.width, -180), 80),
                    y: min(max(profile.rightClusterOffset.y + value.translation.height, -240), 40)
                )
                rightDragDelta = .zero
            }
    }

    private var layoutEditGridOverlay: some View {
        Canvas { context, size in
            let step: CGFloat = 36
            var path = Path()
            var x: CGFloat = 0
            while x <= size.width {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                x += step
            }
            var y: CGFloat = 0
            while y <= size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += step
            }
            context.stroke(path, with: .color(AnimeColors.skyCyan.opacity(0.22)), lineWidth: 1)
        }
        .background(Color.black.opacity(0.28))
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var layoutEditorToolbar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text("拖拽摇杆/键区自由排版")
                    .font(AnimeFont.bodyBold)
                    .foregroundColor(.white)
                Spacer()
                Button("重置位置") {
                    profile.leftClusterOffset = .zero
                    profile.rightClusterOffset = .zero
                    profile.overlayScale = 1.0
                }
                .font(AnimeFont.badge)
                .foregroundColor(AnimeColors.amberStar)
                Button("完成") {
                    isEditingLayout = false
                }
                .buttonStyle(AnimePrimaryButtonStyle())
            }

            HStack(spacing: 12) {
                Picker("方向盘", selection: $profile.directionalMode) {
                    Text("摇杆").tag(DirectionalInputMode.analogJoystick)
                    Text("十字键").tag(DirectionalInputMode.dpad)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 180)

                HStack(spacing: 6) {
                    Text("透明")
                        .font(AnimeFont.badge)
                        .foregroundColor(.white)
                    Slider(value: $profile.overlayOpacity, in: 0.25...1.0)
                }
                HStack(spacing: 6) {
                    Text("缩放")
                        .font(AnimeFont.badge)
                        .foregroundColor(.white)
                    Slider(value: $profile.overlayScale, in: 0.75...1.35)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(GamepadLayoutPreset.allCases) { preset in
                        Button(preset.displayName) {
                            profile.applyPreset(preset)
                        }
                        .font(AnimeFont.badge)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(AnimeColors.pillSurface, in: Capsule())
                        .foregroundColor(.white)
                    }
                }
            }
        }
        .padding(14)
        .background(AnimeColors.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(AnimeColors.sakuraPink.opacity(0.65), lineWidth: 1.2)
        )
        .padding(.horizontal, 14)
        .padding(.top, 56)
    }
}

public struct AnimeAnalogJoystickView: View {
    public let deadzone: CGFloat
    public let hapticEnabled: Bool
    public let isEditing: Bool
    public let onKeyDown: (VirtualKeySpec) -> Void
    public let onKeyUp: (VirtualKeySpec) -> Void

    @State private var knobOffset: CGSize = .zero
    @State private var activeDirections: Set<EmulatorDirection> = []

    private let baseDiameter: CGFloat = 148
    private let knobDiameter: CGFloat = 60
    private var maxRadius: CGFloat { (baseDiameter - knobDiameter) * 0.5 + 10 }

    public var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [AnimeColors.starlightViolet.opacity(0.28), Color.black.opacity(0.45)],
                        center: .center,
                        startRadius: 10,
                        endRadius: baseDiameter * 0.5
                    )
                )
                .frame(width: baseDiameter, height: baseDiameter)
                .overlay(
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [AnimeColors.sakuraPink.opacity(0.85), AnimeColors.skyCyan.opacity(0.75)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 2
                        )
                )

            // 8-direction guide ticks
            ForEach(0..<8, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white.opacity(idx % 2 == 0 ? 0.55 : 0.25))
                    .frame(width: idx % 2 == 0 ? 4 : 3, height: idx % 2 == 0 ? 12 : 7)
                    .offset(y: -(baseDiameter * 0.5 - 12))
                    .rotationEffect(.degrees(Double(idx) * 45))
            }

            // Direction highlight ring indicators
            if activeDirections.contains(.up) { directionGlow(angle: 0) }
            if activeDirections.contains(.right) { directionGlow(angle: 90) }
            if activeDirections.contains(.down) { directionGlow(angle: 180) }
            if activeDirections.contains(.left) { directionGlow(angle: 270) }

            // Glowing anime thumbstick knob
            Circle()
                .fill(
                    LinearGradient(
                        colors: activeDirections.isEmpty
                            ? [AnimeColors.starlightViolet.opacity(0.92), AnimeColors.canvasBottom.opacity(0.92)]
                            : [AnimeColors.sakuraPink, AnimeColors.starlightViolet],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: knobDiameter, height: knobDiameter)
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(0.7), lineWidth: 1.8)
                )
                .overlay(
                    Image(systemName: "sparkles")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white.opacity(0.9))
                )
                .shadow(color: AnimeColors.sakuraPink.opacity(activeDirections.isEmpty ? 0.2 : 0.65), radius: 10)
                .offset(knobOffset)
        }
        .contentShape(Circle())
        .gesture(
            isEditing ? nil :
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let dx = value.location.x - baseDiameter * 0.5
                    let dy = value.location.y - baseDiameter * 0.5
                    let dist = sqrt(dx * dx + dy * dy)
                    let clampedDist = min(dist, maxRadius)
                    let angle = atan2(dy, dx)
                    knobOffset = CGSize(
                        width: cos(angle) * clampedDist,
                        height: sin(angle) * clampedDist
                    )
                    let nextDirs = AnalogStickMapper.directions(
                        dx: dx / maxRadius,
                        dy: dy / maxRadius,
                        deadzone: deadzone
                    )
                    applyDirections(nextDirs)
                }
                .onEnded { _ in
                    withAnimation(.spring(response: 0.18, dampingFraction: 0.72)) {
                        knobOffset = .zero
                    }
                    applyDirections([])
                }
        )
        .onDisappear {
            releaseAll()
        }
    }

    private func directionGlow(angle: Double) -> some View {
        Capsule()
            .fill(AnimeColors.sakuraPink.opacity(0.85))
            .frame(width: 24, height: 5)
            .offset(y: -(baseDiameter * 0.5 - 4))
            .rotationEffect(.degrees(angle))
            .shadow(color: AnimeColors.sakuraPink, radius: 6)
    }

    private func applyDirections(_ next: Set<EmulatorDirection>) {
        if next == activeDirections { return }
        let released = activeDirections.subtracting(next)
        let pressed = next.subtracting(activeDirections)
        for dir in released { onKeyUp(dir.virtualKeySpec) }
        for dir in pressed { onKeyDown(dir.virtualKeySpec) }
        if !pressed.isEmpty && hapticEnabled {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        activeDirections = next
    }

    private func releaseAll() {
        for dir in activeDirections { onKeyUp(dir.virtualKeySpec) }
        activeDirections.removeAll()
        knobOffset = .zero
    }
}

public struct AnimeDirectionalPadView: View {
    public let hapticEnabled: Bool
    public let isEditing: Bool
    public let onKeyDown: (VirtualKeySpec) -> Void
    public let onKeyUp: (VirtualKeySpec) -> Void

    @State private var activeDirections: Set<EmulatorDirection> = []
    private let padSize: CGFloat = 152

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.black.opacity(0.34))
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(AnimeColors.starlightViolet.opacity(0.55), lineWidth: 1.4)
                )

            dpadCell("▲", active: activeDirections.contains(.up)).offset(y: -46)
            dpadCell("▼", active: activeDirections.contains(.down)).offset(y: 46)
            dpadCell("◀", active: activeDirections.contains(.left)).offset(x: -46)
            dpadCell("▶", active: activeDirections.contains(.right)).offset(x: 46)

            Circle()
                .fill(AnimeColors.starlightViolet.opacity(0.35))
                .frame(width: 28, height: 28)
        }
        .frame(width: padSize, height: padSize)
        .contentShape(Rectangle())
        .gesture(
            isEditing ? nil :
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let nx = (value.location.x - padSize * 0.5) / (padSize * 0.5)
                    let ny = (value.location.y - padSize * 0.5) / (padSize * 0.5)
                    let next = AnalogStickMapper.directions(dx: nx, dy: ny, deadzone: 0.24)
                    if next != activeDirections {
                        for dir in activeDirections.subtracting(next) { onKeyUp(dir.virtualKeySpec) }
                        let newlyPressed = next.subtracting(activeDirections)
                        for dir in newlyPressed { onKeyDown(dir.virtualKeySpec) }
                        if !newlyPressed.isEmpty && hapticEnabled {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                        activeDirections = next
                    }
                }
                .onEnded { _ in
                    releaseAll()
                }
        )
        .onDisappear {
            releaseAll()
        }
    }

    private func dpadCell(_ arrow: String, active: Bool) -> some View {
        Text(arrow)
            .font(.system(size: 20, weight: .heavy, design: .rounded))
            .foregroundColor(.white)
            .frame(width: 48, height: 48)
            .background(
                active
                    ? LinearGradient(colors: [AnimeColors.sakuraPink, AnimeColors.starlightViolet], startPoint: .top, endPoint: .bottom)
                    : LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.08)], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(active ? Color.white.opacity(0.8) : Color.white.opacity(0.28), lineWidth: 1.2)
            )
            .shadow(color: active ? AnimeColors.sakuraPink.opacity(0.6) : .clear, radius: 8)
    }

    private func releaseAll() {
        for dir in activeDirections { onKeyUp(dir.virtualKeySpec) }
        activeDirections.removeAll()
    }
}

private struct AnimeMappedKeyButton: View {
    let control: GamepadControlID
    let binding: EmulatorKeyBinding
    let width: CGFloat
    let height: CGFloat
    let isCapsule: Bool
    let turboEnabled: Bool
    let turboRateHz: Double
    let hapticEnabled: Bool
    let isEditing: Bool
    let callbacks: EmulatorControlCallbacks

    @State private var isPressed = false
    @State private var turboTimer: Timer?
    @State private var turboPhaseDown = false

    private var accent: Color {
        switch control {
        case .btnA: return AnimeColors.sakuraPink
        case .btnB: return AnimeColors.amberStar
        case .btnX: return AnimeColors.skyCyan
        case .btnY: return AnimeColors.mintEmerald
        default: return AnimeColors.starlightViolet
        }
    }

    var body: some View {
        let shape: AnyShape = isCapsule ? AnyShape(Capsule()) : AnyShape(Circle())
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 1) {
                Text(binding.shortLabel)
                    .font(AnimeFont.badge)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if !isCapsule {
                    Text(control.chipLabel)
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.72))
                        .scaleEffect(0.72)
                        .frame(height: 11)
                }
            }
            .frame(width: width, height: height)
            .background(
                shape.fill(isPressed ? accent.opacity(0.88) : Color.black.opacity(0.46))
            )
            .overlay(
                Group {
                    if isCapsule {
                        Capsule().strokeBorder(accent.opacity(isPressed ? 1.0 : 0.72), lineWidth: isPressed ? 2.2 : 1.4)
                    } else {
                        Circle().strokeBorder(accent.opacity(isPressed ? 1.0 : 0.72), lineWidth: isPressed ? 2.2 : 1.4)
                    }
                }
            )
            .shadow(color: isPressed ? accent.opacity(0.7) : .clear, radius: 9)
            .scaleEffect(isPressed ? 0.92 : 1.0)

            if turboEnabled {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(AnimeColors.amberStar)
                    .scaleEffect(0.75)
                    .offset(x: 4, y: -4)
            }
        }
        .contentShape(shape)
        .gesture(
            isEditing ? nil :
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !isPressed else { return }
                    isPressed = true
                    if hapticEnabled {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                    callbacks.onBindingPress(binding)
                    turboPhaseDown = true
                    if turboEnabled {
                        startTurboLoop()
                    }
                }
                .onEnded { _ in
                    stopAndRelease()
                }
        )
        .onDisappear {
            stopAndRelease()
        }
    }

    private func startTurboLoop() {
        turboTimer?.invalidate()
        let interval = 1.0 / max(4.0, min(20.0, turboRateHz))
        turboTimer = Timer.scheduledTimer(withTimeInterval: interval * 0.5, repeats: true) { _ in
            Task { @MainActor in
                if turboPhaseDown {
                    callbacks.onBindingRelease(binding)
                    turboPhaseDown = false
                } else {
                    callbacks.onBindingPress(binding)
                    turboPhaseDown = true
                }
            }
        }
    }

    private func stopAndRelease() {
        turboTimer?.invalidate()
        turboTimer = nil
        if isPressed || turboPhaseDown {
            isPressed = false
            turboPhaseDown = false
            callbacks.onBindingRelease(binding)
        }
    }
}
