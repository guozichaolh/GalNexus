import SwiftUI
import UIKit

public struct VirtualKeyboardOverlay: View {
    private enum KeyboardTab: String, CaseIterable, Identifiable {
        case function = "功能键"
        case letters = "字母"
        case numbers = "数字方向"

        var id: String { rawValue }
    }

    public let hapticsEnabled: Bool
    public let onKeyDown: (VirtualKeySpec) -> Void
    public let onKeyUp: (VirtualKeySpec) -> Void
    public let onClose: () -> Void

    @State private var activeTab: KeyboardTab = .function
    @State private var ctrlLatched = false
    @State private var shiftLatched = false
    @State private var altLatched = false

    public init(
        hapticsEnabled: Bool = true,
        onKeyDown: @escaping (VirtualKeySpec) -> Void,
        onKeyUp: @escaping (VirtualKeySpec) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.hapticsEnabled = hapticsEnabled
        self.onKeyDown = onKeyDown
        self.onKeyUp = onKeyUp
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Picker("键盘分组", selection: $activeTab) {
                    ForEach(KeyboardTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)

                modifierToggle("CTRL", isOn: $ctrlLatched, spec: Self.ctrlSpec)
                modifierToggle("SHIFT", isOn: $shiftLatched, spec: Self.shiftSpec)
                modifierToggle("ALT", isOn: $altLatched, spec: Self.altSpec)

                Button(action: onClose) {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .padding(8)
                        .background(AnimeColors.sakuraPink.opacity(0.75), in: Circle())
                }
            }

            switch activeTab {
            case .function:
                keyRow(Self.funcRow1)
                keyRow(Self.funcRow2)
                keyRow(Self.funcRow3)
            case .letters:
                keyRow(Self.letterRow1)
                keyRow(Self.letterRow2)
                keyRow(Self.letterRow3)
            case .numbers:
                keyRow(Self.digitRow)
                keyRow(Self.navRow)
            }
        }
        .padding(10)
        .background(AnimeColors.cardSurface.opacity(0.95), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(AnimeColors.starlightViolet.opacity(0.5), lineWidth: 1.2)
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
        .onDisappear {
            if ctrlLatched { onKeyUp(Self.ctrlSpec) }
            if shiftLatched { onKeyUp(Self.shiftSpec) }
            if altLatched { onKeyUp(Self.altSpec) }
        }
    }

    private func modifierToggle(_ label: String, isOn: Binding<Bool>, spec: VirtualKeySpec) -> some View {
        Button {
            if hapticsEnabled {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            isOn.wrappedValue.toggle()
            if isOn.wrappedValue {
                onKeyDown(spec)
            } else {
                onKeyUp(spec)
            }
        } label: {
            Text(label)
                .font(AnimeFont.badge)
                .foregroundColor(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(isOn.wrappedValue ? AnimeColors.amberStar : Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 9))
        }
    }

    private func keyRow(_ keys: [VirtualKeySpec]) -> some View {
        HStack(spacing: 5) {
            ForEach(keys, id: \.self) { spec in
                Button {
                    tapKey(spec)
                } label: {
                    Text(spec.label)
                        .font(AnimeFont.badge)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8))
                }
            }
        }
    }

    private func tapKey(_ spec: VirtualKeySpec) {
        if hapticsEnabled {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        onKeyDown(spec)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.055) {
            onKeyUp(spec)
        }
    }

    private static let ctrlSpec = VirtualKeySpec(label: "CTL", key: "Control", code: "ControlLeft", keyCode: 17, sdlKeyCode: 0x400000E0)
    private static let shiftSpec = VirtualKeySpec(label: "SHF", key: "Shift", code: "ShiftLeft", keyCode: 16, sdlKeyCode: 0x400000E1)
    private static let altSpec = VirtualKeySpec(label: "ALT", key: "Alt", code: "AltLeft", keyCode: 18, sdlKeyCode: 0x400000E2)

    private static let funcRow1: [VirtualKeySpec] = (1...6).map { i in
        VirtualKeySpec(label: "F\(i)", key: "F\(i)", code: "F\(i)", keyCode: 111 + i, sdlKeyCode: UInt32(0x40000039 + i))
    }
    private static let funcRow2: [VirtualKeySpec] = (7...12).map { i in
        VirtualKeySpec(label: "F\(i)", key: "F\(i)", code: "F\(i)", keyCode: 111 + i, sdlKeyCode: UInt32(0x40000039 + i))
    }
    private static let funcRow3: [VirtualKeySpec] = [
        VirtualKeySpec(label: "ESC", key: "Escape", code: "Escape", keyCode: 27, sdlKeyCode: 27),
        VirtualKeySpec(label: "TAB", key: "Tab", code: "Tab", keyCode: 9, sdlKeyCode: 9),
        VirtualKeySpec(label: "SPC", key: " ", code: "Space", keyCode: 32, sdlKeyCode: 32),
        VirtualKeySpec(label: "DEL", key: "Backspace", code: "Backspace", keyCode: 8, sdlKeyCode: 8),
        VirtualKeySpec(label: "OK", key: "Enter", code: "Enter", keyCode: 13, sdlKeyCode: 13)
    ]

    private static func letters(_ chars: String) -> [VirtualKeySpec] {
        chars.map { ch in
            let lower = String(ch).lowercased()
            let upper = String(ch).uppercased()
            let ascii = Int(upper.unicodeScalars.first!.value)
            let sdl = UInt32(lower.unicodeScalars.first!.value)
            return VirtualKeySpec(label: upper, key: lower, code: "Key\(upper)", keyCode: ascii, sdlKeyCode: sdl)
        }
    }

    private static let letterRow1 = letters("QWERTYUIOP")
    private static let letterRow2 = letters("ASDFGHJKL")
    private static let letterRow3 = letters("ZXCVBNM")

    private static let digitRow: [VirtualKeySpec] = (0...9).map { d in
        let s = "\(d)"
        return VirtualKeySpec(label: s, key: s, code: "Digit\(s)", keyCode: 48 + d, sdlKeyCode: UInt32(48 + d))
    }

    private static let navRow: [VirtualKeySpec] = [
        .left, .up, .down, .right,
        VirtualKeySpec(label: "PgU", key: "PageUp", code: "PageUp", keyCode: 33, sdlKeyCode: 0x4000004B),
        VirtualKeySpec(label: "PgD", key: "PageDown", code: "PageDown", keyCode: 34, sdlKeyCode: 0x4000004E),
        VirtualKeySpec(label: "HOM", key: "Home", code: "Home", keyCode: 36, sdlKeyCode: 0x4000004A),
        VirtualKeySpec(label: "END", key: "End", code: "End", keyCode: 35, sdlKeyCode: 0x4000004D)
    ]
}
