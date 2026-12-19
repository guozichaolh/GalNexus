import SwiftUI
import UIKit

public enum TouchDispatcherEvent {
    case trigger(GalTouchAction)
    case skipHoldChanged(Bool)
}

public final class WebTouchGestureController: NSObject, UIGestureRecognizerDelegate {
    private weak var targetView: UIView?
    private var config: GestureConfig
    private let onEvent: (TouchDispatcherEvent) -> Void
    private var attachedRecognizers: [UIGestureRecognizer] = []
    private weak var longPressRecognizer: UILongPressGestureRecognizer?

    public init(targetView: UIView, config: GestureConfig, onEvent: @escaping (TouchDispatcherEvent) -> Void) {
        self.targetView = targetView
        self.config = config
        self.onEvent = onEvent
        super.init()
        installRecognizers()
    }

    public func updateConfig(_ newConfig: GestureConfig) {
        self.config = newConfig
        longPressRecognizer?.minimumPressDuration = max(0.2, newConfig.longPressDurationSec)
    }

    public func detach() {
        for rec in attachedRecognizers {
            targetView?.removeGestureRecognizer(rec)
        }
        attachedRecognizers.removeAll()
        longPressRecognizer = nil
    }

    private func installRecognizers() {
        guard let view = targetView else { return }

        let twoTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap))
        twoTap.numberOfTouchesRequired = 2
        configureNonBlocking(twoTap)

        let threeTap = UITapGestureRecognizer(target: self, action: #selector(handleThreeFingerTap))
        threeTap.numberOfTouchesRequired = 3
        configureNonBlocking(threeTap)

        let twoSwipeDown = UISwipeGestureRecognizer(target: self, action: #selector(handleTwoFingerSwipeDown))
        twoSwipeDown.numberOfTouchesRequired = 2
        twoSwipeDown.direction = .down
        configureNonBlocking(twoSwipeDown)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = max(0.2, config.longPressDurationSec)
        configureNonBlocking(longPress)
        longPressRecognizer = longPress

        [twoTap, threeTap, twoSwipeDown, longPress].forEach {
            view.addGestureRecognizer($0)
            attachedRecognizers.append($0)
        }
    }

    private func configureNonBlocking(_ rec: UIGestureRecognizer) {
        rec.cancelsTouchesInView = false
        rec.delaysTouchesBegan = false
        rec.delaysTouchesEnded = false
        rec.delegate = self
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    @objc private func handleTwoFingerTap() {
        onEvent(.trigger(config.twoFingerTap))
    }

    @objc private func handleThreeFingerTap() {
        onEvent(.trigger(config.threeFingerTap))
    }

    @objc private func handleTwoFingerSwipeDown() {
        onEvent(.trigger(config.twoFingerSwipeDown))
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            if config.longPress == .skipHold {
                onEvent(.skipHoldChanged(true))
            } else {
                onEvent(.trigger(config.longPress))
            }
        case .ended, .cancelled, .failed:
            if config.longPress == .skipHold {
                onEvent(.skipHoldChanged(false))
            }
        default:
            break
        }
    }
}

public struct VirtualKeySpec: Hashable {
    public let label: String
    public let key: String
    public let code: String
    public let keyCode: Int
    public let sdlKeyCode: UInt32

    public init(label: String, key: String, code: String, keyCode: Int, sdlKeyCode: UInt32? = nil) {
        self.label = label
        self.key = key
        self.code = code
        self.keyCode = keyCode
        if let sdlKeyCode {
            self.sdlKeyCode = sdlKeyCode
        } else {
            switch keyCode {
            case 37: self.sdlKeyCode = 0x40000050
            case 38: self.sdlKeyCode = 0x40000052
            case 39: self.sdlKeyCode = 0x4000004F
            case 40: self.sdlKeyCode = 0x40000051
            case 13: self.sdlKeyCode = 13
            case 27: self.sdlKeyCode = 27
            case 16: self.sdlKeyCode = 0x400000E1
            case 17: self.sdlKeyCode = 0x400000E0
            case 33: self.sdlKeyCode = 0x4000004B
            case 34: self.sdlKeyCode = 0x4000004E
            default: self.sdlKeyCode = UInt32(max(0, keyCode))
            }
        }
    }

    public static let up = VirtualKeySpec(label: "▲", key: "ArrowUp", code: "ArrowUp", keyCode: 38, sdlKeyCode: 0x40000052)
    public static let down = VirtualKeySpec(label: "▼", key: "ArrowDown", code: "ArrowDown", keyCode: 40, sdlKeyCode: 0x40000051)
    public static let left = VirtualKeySpec(label: "◀", key: "ArrowLeft", code: "ArrowLeft", keyCode: 37, sdlKeyCode: 0x40000050)
    public static let right = VirtualKeySpec(label: "▶", key: "ArrowRight", code: "ArrowRight", keyCode: 39, sdlKeyCode: 0x4000004F)
    public static let confirm = VirtualKeySpec(label: "确定", key: "Enter", code: "Enter", keyCode: 13, sdlKeyCode: 13)
    public static let cancel = VirtualKeySpec(label: "菜单", key: "Escape", code: "Escape", keyCode: 27, sdlKeyCode: 27)
    public static let shift = VirtualKeySpec(label: "奔跑", key: "Shift", code: "ShiftLeft", keyCode: 16, sdlKeyCode: 0x400000E1)
}

public struct VirtualGamepadOverlay: View {
    public let onKeyDown: (VirtualKeySpec) -> Void
    public let onKeyUp: (VirtualKeySpec) -> Void

    public init(onKeyDown: @escaping (VirtualKeySpec) -> Void, onKeyUp: @escaping (VirtualKeySpec) -> Void) {
        self.onKeyDown = onKeyDown
        self.onKeyUp = onKeyUp
    }

    public var body: some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom) {
                dpadCluster
                Spacer()
                actionCluster
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 22)
        }
    }

    private var dpadCluster: some View {
        VStack(spacing: 4) {
            VirtualKeyButton(spec: .up, size: 46, onKeyDown: onKeyDown, onKeyUp: onKeyUp)
            HStack(spacing: 4) {
                VirtualKeyButton(spec: .left, size: 46, onKeyDown: onKeyDown, onKeyUp: onKeyUp)
                Spacer().frame(width: 42, height: 42)
                VirtualKeyButton(spec: .right, size: 46, onKeyDown: onKeyDown, onKeyUp: onKeyUp)
            }
            VirtualKeyButton(spec: .down, size: 46, onKeyDown: onKeyDown, onKeyUp: onKeyUp)
        }
        .padding(8)
        .background(.ultraThinMaterial.opacity(0.45), in: RoundedRectangle(cornerRadius: 18))
    }

    private var actionCluster: some View {
        VStack(spacing: 10) {
            VirtualKeyButton(spec: .shift, size: 50, onKeyDown: onKeyDown, onKeyUp: onKeyUp)
            HStack(spacing: 12) {
                VirtualKeyButton(spec: .cancel, size: 54, onKeyDown: onKeyDown, onKeyUp: onKeyUp)
                VirtualKeyButton(spec: .confirm, size: 60, onKeyDown: onKeyDown, onKeyUp: onKeyUp)
            }
        }
        .padding(8)
        .background(.ultraThinMaterial.opacity(0.45), in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct VirtualKeyButton: View {
    let spec: VirtualKeySpec
    let size: CGFloat
    let onKeyDown: (VirtualKeySpec) -> Void
    let onKeyUp: (VirtualKeySpec) -> Void

    @State private var isPressed = false

    var body: some View {
        Text(spec.label)
            .font(.system(size: 15, weight: .bold, design: .rounded))
            .foregroundColor(.white)
            .frame(width: size, height: size)
            .background(isPressed ? Color.accentColor.opacity(0.85) : Color.black.opacity(0.45))
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !isPressed {
                            isPressed = true
                            onKeyDown(spec)
                        }
                    }
                    .onEnded { _ in
                        if isPressed {
                            isPressed = false
                            onKeyUp(spec)
                        }
                    }
            )
    }
}
