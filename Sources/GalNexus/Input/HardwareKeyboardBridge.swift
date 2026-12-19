import Foundation
import GameController

public enum HardwareKeyboardShortcut {
    case quickSave
    case quickLoad
    case togglePause
    case captureScreenshot
}

@MainActor
public final class HardwareKeyboardBridge: ObservableObject {
    @Published public private(set) var isConnected: Bool = false

    private var activeKeyboard: GCKeyboard?
    private var onKeyDown: ((VirtualKeySpec) -> Void)?
    private var onKeyUp: ((VirtualKeySpec) -> Void)?
    private var onShortcut: ((HardwareKeyboardShortcut) -> Void)?
    private var commandDown: Bool = false
    private var observers: [NSObjectProtocol] = []

    public init() {
        registerObservers()
        refreshConnection()
    }

    deinit {
        let center = NotificationCenter.default
        for token in observers {
            center.removeObserver(token)
        }
    }

    public func bindSession(
        onKeyDown: @escaping (VirtualKeySpec) -> Void,
        onKeyUp: @escaping (VirtualKeySpec) -> Void,
        onShortcut: @escaping (HardwareKeyboardShortcut) -> Void
    ) {
        self.onKeyDown = onKeyDown
        self.onKeyUp = onKeyUp
        self.onShortcut = onShortcut
        commandDown = false
        attachHandler()
    }

    public func unbindSession() {
        activeKeyboard?.keyboardInput?.keyChangedHandler = nil
        onKeyDown = nil
        onKeyUp = nil
        onShortcut = nil
        commandDown = false
    }

    public func refreshConnection() {
        if let kb = GCKeyboard.coalesced {
            activeKeyboard = kb
            isConnected = true
            attachHandler()
        } else {
            activeKeyboard?.keyboardInput?.keyChangedHandler = nil
            activeKeyboard = nil
            isConnected = false
        }
    }

    private func registerObservers() {
        let center = NotificationCenter.default
        let conn = center.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshConnection() }
        }
        let disconn = center.addObserver(forName: .GCKeyboardDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshConnection() }
        }
        observers = [conn, disconn]
    }

    private func attachHandler() {
        guard onKeyDown != nil, let input = activeKeyboard?.keyboardInput else { return }
        input.keyChangedHandler = { [weak self] _, _, keyCode, pressed in
            Task { @MainActor in
                guard let self else { return }
                if keyCode == .leftGUI || keyCode == .rightGUI {
                    self.commandDown = pressed
                    return
                }

                if pressed && self.commandDown {
                    switch keyCode {
                    case .keyS:
                        self.onShortcut?(.quickSave)
                        return
                    case .keyL:
                        self.onShortcut?(.quickLoad)
                        return
                    case .keyP:
                        self.onShortcut?(.togglePause)
                        return
                    case .keyK:
                        self.onShortcut?(.captureScreenshot)
                        return
                    default:
                        break
                    }
                }

                guard let spec = Self.mapKeyCode(keyCode) else { return }
                if pressed {
                    self.onKeyDown?(spec)
                } else {
                    self.onKeyUp?(spec)
                }
            }
        }
    }

    public static func mapKeyCode(_ code: GCKeyCode) -> VirtualKeySpec? {
        switch code {
        case .upArrow: return .up
        case .downArrow: return .down
        case .leftArrow: return .left
        case .rightArrow: return .right
        case .returnOrEnter, .keypadEnter: return VirtualKeySpec(label: "OK", key: "Enter", code: "Enter", keyCode: 13, sdlKeyCode: 13)
        case .escape: return VirtualKeySpec(label: "ESC", key: "Escape", code: "Escape", keyCode: 27, sdlKeyCode: 27)
        case .spacebar: return VirtualKeySpec(label: "SPC", key: " ", code: "Space", keyCode: 32, sdlKeyCode: 32)
        case .tab: return VirtualKeySpec(label: "TAB", key: "Tab", code: "Tab", keyCode: 9, sdlKeyCode: 9)
        case .deleteOrBackspace: return VirtualKeySpec(label: "DEL", key: "Backspace", code: "Backspace", keyCode: 8, sdlKeyCode: 8)
        case .leftShift, .rightShift: return VirtualKeySpec(label: "SHF", key: "Shift", code: "ShiftLeft", keyCode: 16, sdlKeyCode: 0x400000E1)
        case .leftControl, .rightControl: return VirtualKeySpec(label: "CTL", key: "Control", code: "ControlLeft", keyCode: 17, sdlKeyCode: 0x400000E0)
        case .leftAlt, .rightAlt: return VirtualKeySpec(label: "ALT", key: "Alt", code: "AltLeft", keyCode: 18, sdlKeyCode: 0x400000E2)
        case .pageUp: return VirtualKeySpec(label: "PgU", key: "PageUp", code: "PageUp", keyCode: 33, sdlKeyCode: 0x4000004B)
        case .pageDown: return VirtualKeySpec(label: "PgD", key: "PageDown", code: "PageDown", keyCode: 34, sdlKeyCode: 0x4000004E)
        case .home: return VirtualKeySpec(label: "HOM", key: "Home", code: "Home", keyCode: 36, sdlKeyCode: 0x4000004A)
        case .end: return VirtualKeySpec(label: "END", key: "End", code: "End", keyCode: 35, sdlKeyCode: 0x4000004D)
        case .F1: return VirtualKeySpec(label: "F1", key: "F1", code: "F1", keyCode: 112, sdlKeyCode: 0x4000003A)
        case .F2: return VirtualKeySpec(label: "F2", key: "F2", code: "F2", keyCode: 113, sdlKeyCode: 0x4000003B)
        case .F3: return VirtualKeySpec(label: "F3", key: "F3", code: "F3", keyCode: 114, sdlKeyCode: 0x4000003C)
        case .F4: return VirtualKeySpec(label: "F4", key: "F4", code: "F4", keyCode: 115, sdlKeyCode: 0x4000003D)
        case .F5: return VirtualKeySpec(label: "F5", key: "F5", code: "F5", keyCode: 116, sdlKeyCode: 0x4000003E)
        case .F6: return VirtualKeySpec(label: "F6", key: "F6", code: "F6", keyCode: 117, sdlKeyCode: 0x4000003F)
        case .F7: return VirtualKeySpec(label: "F7", key: "F7", code: "F7", keyCode: 118, sdlKeyCode: 0x40000040)
        case .F8: return VirtualKeySpec(label: "F8", key: "F8", code: "F8", keyCode: 119, sdlKeyCode: 0x40000041)
        case .F9: return VirtualKeySpec(label: "F9", key: "F9", code: "F9", keyCode: 120, sdlKeyCode: 0x40000042)
        case .F10: return VirtualKeySpec(label: "F10", key: "F10", code: "F10", keyCode: 121, sdlKeyCode: 0x40000043)
        case .F11: return VirtualKeySpec(label: "F11", key: "F11", code: "F11", keyCode: 122, sdlKeyCode: 0x40000044)
        case .F12: return VirtualKeySpec(label: "F12", key: "F12", code: "F12", keyCode: 123, sdlKeyCode: 0x40000045)
        default:
            return mapAlphanumeric(code)
        }
    }

    private static func mapAlphanumeric(_ code: GCKeyCode) -> VirtualKeySpec? {
        let letters: [(GCKeyCode, String, Int, UInt32)] = [
            (.keyA, "a", 65, 97), (.keyB, "b", 66, 98), (.keyC, "c", 67, 99), (.keyD, "d", 68, 100),
            (.keyE, "e", 69, 101), (.keyF, "f", 70, 102), (.keyG, "g", 71, 103), (.keyH, "h", 72, 104),
            (.keyI, "i", 73, 105), (.keyJ, "j", 74, 106), (.keyK, "k", 75, 107), (.keyL, "l", 76, 108),
            (.keyM, "m", 77, 109), (.keyN, "n", 78, 110), (.keyO, "o", 79, 111), (.keyP, "p", 80, 112),
            (.keyQ, "q", 81, 113), (.keyR, "r", 82, 114), (.keyS, "s", 83, 115), (.keyT, "t", 84, 116),
            (.keyU, "u", 85, 117), (.keyV, "v", 86, 118), (.keyW, "w", 87, 119), (.keyX, "x", 88, 120),
            (.keyY, "y", 89, 121), (.keyZ, "z", 90, 122),
            (.zero, "0", 48, 48), (.one, "1", 49, 49), (.two, "2", 50, 50), (.three, "3", 51, 51),
            (.four, "4", 52, 52), (.five, "5", 53, 53), (.six, "6", 54, 54), (.seven, "7", 55, 55),
            (.eight, "8", 56, 56), (.nine, "9", 57, 57)
        ]
        for (gc, ch, jsCode, sdlCode) in letters where gc == code {
            return VirtualKeySpec(label: ch.uppercased(), key: ch, code: ch.count == 1 && ch.first!.isLetter ? "Key\(ch.uppercased())" : "Digit\(ch)", keyCode: jsCode, sdlKeyCode: sdlCode)
        }
        return nil
    }
}
