import CoreGraphics
import Foundation
import GalCoreABI

public enum EmulatorDirection: String, CaseIterable, Codable, Hashable {
    case up
    case down
    case left
    case right

    public var virtualKeySpec: VirtualKeySpec {
        switch self {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        }
    }
}

public enum AnalogStickMapper {
    /*
     * Converts normalized joystick deflection (dx, dy in -1...1, screen coords: +y is down)
     * into 8-way directional flags honoring the configured deadzone.
     */
    public static func directions(dx: CGFloat, dy: CGFloat, deadzone: CGFloat) -> Set<EmulatorDirection> {
        let clampedDZ = min(max(deadzone, 0.05), 0.75)
        let mag = sqrt(dx * dx + dy * dy)
        guard mag >= clampedDZ else { return [] }

        let nx = dx / mag
        let ny = dy / mag
        let axisThreshold: CGFloat = 0.382683 // sin(22.5°) for crisp 8-way sectors

        var result: Set<EmulatorDirection> = []
        if ny <= -axisThreshold {
            result.insert(.up)
        } else if ny >= axisThreshold {
            result.insert(.down)
        }
        if nx <= -axisThreshold {
            result.insert(.left)
        } else if nx >= axisThreshold {
            result.insert(.right)
        }
        return result
    }
}

public enum GamepadControlID: String, CaseIterable, Codable, Identifiable, Hashable {
    case btnA
    case btnB
    case btnX
    case btnY
    case btnL
    case btnR
    case btnStart
    case btnSelect

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .btnA: return "A 键（右侧主确认）"
        case .btnB: return "B 键（下侧取消）"
        case .btnX: return "X 键（上侧功能）"
        case .btnY: return "Y 键（左侧辅助）"
        case .btnL: return "L 肩键（左肩）"
        case .btnR: return "R 肩键（右肩）"
        case .btnStart: return "Start（开始 / 菜单）"
        case .btnSelect: return "Select（选择 / 履历）"
        }
    }

    public var chipLabel: String {
        switch self {
        case .btnA: return "A"
        case .btnB: return "B"
        case .btnX: return "X"
        case .btnY: return "Y"
        case .btnL: return "L"
        case .btnR: return "R"
        case .btnStart: return "ST"
        case .btnSelect: return "SL"
        }
    }
}

public enum EmulatorKeyBinding: String, CaseIterable, Codable, Identifiable, Hashable {
    // Directional
    case arrowUp
    case arrowDown
    case arrowLeft
    case arrowRight

    // Core control keys
    case enter
    case escape
    case space
    case shift
    case control
    case tab
    case pageUp
    case pageDown

    // Common PC / RPG / ADV keys
    case keyZ
    case keyX
    case keyC
    case keyA
    case keyS
    case keyD
    case keyW
    case keyQ
    case keyE
    case key1
    case key2
    case key3
    case key4
    case f1
    case f5
    case f9
    case f12

    // Emulator macro actions
    case actionConfirm
    case actionCancel
    case actionBacklog
    case actionAuto
    case actionSkipHold
    case actionHideUI
    case actionQuickSave
    case actionQuickLoad
    case actionScreenshot
    case actionFastForwardToggle
    case actionForceSkipVideo

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .arrowUp: return "方向键 ↑"
        case .arrowDown: return "方向键 ↓"
        case .arrowLeft: return "方向键 ←"
        case .arrowRight: return "方向键 →"
        case .enter: return "Enter（确认）"
        case .escape: return "Escape（返回/菜单）"
        case .space: return "Space（空格）"
        case .shift: return "Shift（奔跑/加速）"
        case .control: return "Ctrl（按住快进）"
        case .tab: return "Tab"
        case .pageUp: return "PageUp（履历上翻）"
        case .pageDown: return "PageDown"
        case .keyZ: return "键盘 Z"
        case .keyX: return "键盘 X"
        case .keyC: return "键盘 C"
        case .keyA: return "键盘 A"
        case .keyS: return "键盘 S"
        case .keyD: return "键盘 D"
        case .keyW: return "键盘 W"
        case .keyQ: return "键盘 Q"
        case .keyE: return "键盘 E"
        case .key1: return "数字键 1"
        case .key2: return "数字键 2"
        case .key3: return "数字键 3"
        case .key4: return "数字键 4"
        case .f1: return "F1"
        case .f5: return "F5（常用快存）"
        case .f9: return "F9（常用快读）"
        case .f12: return "F12（重置）"
        case .actionConfirm: return "动作：推进/确认"
        case .actionCancel: return "动作：右键/菜单"
        case .actionBacklog: return "动作：打开履历"
        case .actionAuto: return "动作：切换自动播放"
        case .actionSkipHold: return "动作：按住快进"
        case .actionHideUI: return "动作：隐藏对话框"
        case .actionQuickSave: return "动作：快存 Slot 0"
        case .actionQuickLoad: return "动作：快读 Slot 0"
        case .actionScreenshot: return "动作：保存截图"
        case .actionFastForwardToggle: return "动作：切换变速 (1x/2x)"
        case .actionForceSkipVideo: return "动作：强制跳过视频"
        }
    }

    public var shortLabel: String {
        switch self {
        case .arrowUp: return "▲"
        case .arrowDown: return "▼"
        case .arrowLeft: return "◀"
        case .arrowRight: return "▶"
        case .enter: return "OK"
        case .escape: return "ESC"
        case .space: return "SPC"
        case .shift: return "SHF"
        case .control: return "CTL"
        case .tab: return "TAB"
        case .pageUp: return "PgU"
        case .pageDown: return "PgD"
        case .keyZ: return "Z"
        case .keyX: return "X"
        case .keyC: return "C"
        case .keyA: return "A"
        case .keyS: return "S"
        case .keyD: return "D"
        case .keyW: return "W"
        case .keyQ: return "Q"
        case .keyE: return "E"
        case .key1: return "1"
        case .key2: return "2"
        case .key3: return "3"
        case .key4: return "4"
        case .f1: return "F1"
        case .f5: return "F5"
        case .f9: return "F9"
        case .f12: return "F12"
        case .actionConfirm: return "确认"
        case .actionCancel: return "菜单"
        case .actionBacklog: return "履历"
        case .actionAuto: return "自动"
        case .actionSkipHold: return "快进"
        case .actionHideUI: return "藏框"
        case .actionQuickSave: return "快存"
        case .actionQuickLoad: return "快读"
        case .actionScreenshot: return "截图"
        case .actionFastForwardToggle: return "变速"
        case .actionForceSkipVideo: return "跳片"
        }
    }

    public var virtualKeySpec: VirtualKeySpec? {
        switch self {
        case .arrowUp: return VirtualKeySpec(label: "▲", key: "ArrowUp", code: "ArrowUp", keyCode: 38, sdlKeyCode: 0x40000052)
        case .arrowDown: return VirtualKeySpec(label: "▼", key: "ArrowDown", code: "ArrowDown", keyCode: 40, sdlKeyCode: 0x40000051)
        case .arrowLeft: return VirtualKeySpec(label: "◀", key: "ArrowLeft", code: "ArrowLeft", keyCode: 37, sdlKeyCode: 0x40000050)
        case .arrowRight: return VirtualKeySpec(label: "▶", key: "ArrowRight", code: "ArrowRight", keyCode: 39, sdlKeyCode: 0x4000004F)
        case .enter: return VirtualKeySpec(label: "OK", key: "Enter", code: "Enter", keyCode: 13, sdlKeyCode: 13)
        case .escape: return VirtualKeySpec(label: "ESC", key: "Escape", code: "Escape", keyCode: 27, sdlKeyCode: 27)
        case .space: return VirtualKeySpec(label: "SPC", key: " ", code: "Space", keyCode: 32, sdlKeyCode: 32)
        case .shift: return VirtualKeySpec(label: "SHF", key: "Shift", code: "ShiftLeft", keyCode: 16, sdlKeyCode: 0x400000E1)
        case .control: return VirtualKeySpec(label: "CTL", key: "Control", code: "ControlLeft", keyCode: 17, sdlKeyCode: 0x400000E0)
        case .tab: return VirtualKeySpec(label: "TAB", key: "Tab", code: "Tab", keyCode: 9, sdlKeyCode: 9)
        case .pageUp: return VirtualKeySpec(label: "PgU", key: "PageUp", code: "PageUp", keyCode: 33, sdlKeyCode: 0x4000004B)
        case .pageDown: return VirtualKeySpec(label: "PgD", key: "PageDown", code: "PageDown", keyCode: 34, sdlKeyCode: 0x4000004E)
        case .keyZ: return VirtualKeySpec(label: "Z", key: "z", code: "KeyZ", keyCode: 90, sdlKeyCode: 122)
        case .keyX: return VirtualKeySpec(label: "X", key: "x", code: "KeyX", keyCode: 88, sdlKeyCode: 120)
        case .keyC: return VirtualKeySpec(label: "C", key: "c", code: "KeyC", keyCode: 67, sdlKeyCode: 99)
        case .keyA: return VirtualKeySpec(label: "A", key: "a", code: "KeyA", keyCode: 65, sdlKeyCode: 97)
        case .keyS: return VirtualKeySpec(label: "S", key: "s", code: "KeyS", keyCode: 83, sdlKeyCode: 115)
        case .keyD: return VirtualKeySpec(label: "D", key: "d", code: "KeyD", keyCode: 68, sdlKeyCode: 100)
        case .keyW: return VirtualKeySpec(label: "W", key: "w", code: "KeyW", keyCode: 87, sdlKeyCode: 119)
        case .keyQ: return VirtualKeySpec(label: "Q", key: "q", code: "KeyQ", keyCode: 81, sdlKeyCode: 113)
        case .keyE: return VirtualKeySpec(label: "E", key: "e", code: "KeyE", keyCode: 69, sdlKeyCode: 101)
        case .key1: return VirtualKeySpec(label: "1", key: "1", code: "Digit1", keyCode: 49, sdlKeyCode: 49)
        case .key2: return VirtualKeySpec(label: "2", key: "2", code: "Digit2", keyCode: 50, sdlKeyCode: 50)
        case .key3: return VirtualKeySpec(label: "3", key: "3", code: "Digit3", keyCode: 51, sdlKeyCode: 51)
        case .key4: return VirtualKeySpec(label: "4", key: "4", code: "Digit4", keyCode: 52, sdlKeyCode: 52)
        case .f1: return VirtualKeySpec(label: "F1", key: "F1", code: "F1", keyCode: 112, sdlKeyCode: 0x4000003A)
        case .f5: return VirtualKeySpec(label: "F5", key: "F5", code: "F5", keyCode: 116, sdlKeyCode: 0x4000003E)
        case .f9: return VirtualKeySpec(label: "F9", key: "F9", code: "F9", keyCode: 120, sdlKeyCode: 0x40000042)
        case .f12: return VirtualKeySpec(label: "F12", key: "F12", code: "F12", keyCode: 123, sdlKeyCode: 0x40000045)
        default: return nil
        }
    }

    public var nativeAction: gal_action_t? {
        switch self {
        case .actionConfirm: return GAL_ACTION_CONFIRM
        case .actionCancel: return GAL_ACTION_CANCEL_MENU
        case .actionBacklog: return GAL_ACTION_BACKLOG
        case .actionAuto: return GAL_ACTION_AUTO_TOGGLE
        case .actionSkipHold: return GAL_ACTION_SKIP_HOLD_START
        case .actionHideUI: return GAL_ACTION_HIDE_UI_TOGGLE
        case .actionQuickSave: return GAL_ACTION_QUICK_SAVE
        case .actionQuickLoad: return GAL_ACTION_QUICK_LOAD
        case .actionForceSkipVideo: return GAL_ACTION_FORCE_SKIP_VIDEO
        default: return nil
        }
    }

    public var webAction: String? {
        switch self {
        case .actionConfirm: return "confirm"
        case .actionCancel: return "cancel"
        case .actionBacklog: return "backlog"
        case .actionAuto: return "auto_toggle"
        case .actionSkipHold: return "skip_hold_start"
        case .actionHideUI: return "hide_ui"
        case .actionForceSkipVideo: return "force_skip_video"
        default: return nil
        }
    }

    public var isMacroAction: Bool {
        virtualKeySpec == nil
    }
}

public enum DirectionalInputMode: String, CaseIterable, Codable, Identifiable {
    case analogJoystick
    case dpad

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .analogJoystick: return "360° 模拟摇杆"
        case .dpad: return "滑指十字键"
        }
    }
}

public enum GamepadLayoutPreset: String, CaseIterable, Codable, Identifiable {
    case galgameVN
    case rpgClassic
    case actionArcade

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .galgameVN: return "视觉小说 (VN)"
        case .rpgClassic: return "RPG 摇杆经典"
        case .actionArcade: return "动作全键 + 连发"
        }
    }
}

public enum DisplayAspectMode: String, CaseIterable, Codable, Identifiable {
    case fit
    case fill
    case fourByThree
    case sixteenByNine

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fit: return "等比自适应"
        case .fill: return "铺满全屏"
        case .fourByThree: return "4:3 经典"
        case .sixteenByNine: return "16:9 宽屏"
        }
    }
}

public enum DisplayVisualFilter: String, CaseIterable, Codable, Identifiable {
    case none
    case crtScanlines
    case lcdGrid
    case warmNight

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "原画清晰"
        case .crtScanlines: return "CRT 扫描线"
        case .lcdGrid: return "LCD 掌机格"
        case .warmNight: return "夜间护眼暖光"
        }
    }
}

public enum EmulationSpeedMultiplier: Double, CaseIterable, Codable, Identifiable {
    case x0_5 = 0.5
    case x1 = 1.0
    case x1_5 = 1.5
    case x2 = 2.0
    case x3 = 3.0

    public var id: Double { rawValue }

    public var displayLabel: String {
        switch self {
        case .x0_5: return "0.5x"
        case .x1: return "1.0x"
        case .x1_5: return "1.5x"
        case .x2: return "2.0x"
        case .x3: return "3.0x"
        }
    }

    public func next() -> EmulationSpeedMultiplier {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .x1 }
        return all[(idx + 1) % all.count]
    }
}

public struct CGPointCodable: Codable, Hashable {
    public var x: Double
    public var y: Double

    public static let zero = CGPointCodable(x: 0, y: 0)

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var cgSize: CGSize {
        CGSize(width: x, height: y)
    }
}

public struct EmulatorControlProfile: Codable, Hashable {
    public var directionalMode: DirectionalInputMode
    public var joystickDeadzone: Double
    public var overlayOpacity: Double
    public var overlayScale: Double
    public var hapticFeedbackEnabled: Bool
    public var showShoulderButtons: Bool
    public var showFPSOverlay: Bool
    public var turboButtons: Set<GamepadControlID>
    public var turboRateHz: Double
    public var keyMappings: [GamepadControlID: EmulatorKeyBinding]
    public var leftClusterOffset: CGPointCodable
    public var rightClusterOffset: CGPointCodable
    public var aspectRatioMode: DisplayAspectMode
    public var visualFilterMode: DisplayVisualFilter
    public var emulationSpeed: EmulationSpeedMultiplier

    public init(
        directionalMode: DirectionalInputMode = .analogJoystick,
        joystickDeadzone: Double = 0.22,
        overlayOpacity: Double = 0.72,
        overlayScale: Double = 1.0,
        hapticFeedbackEnabled: Bool = true,
        showShoulderButtons: Bool = true,
        showFPSOverlay: Bool = false,
        turboButtons: Set<GamepadControlID> = [],
        turboRateHz: Double = 12.0,
        keyMappings: [GamepadControlID: EmulatorKeyBinding] = EmulatorControlProfile.defaultRPGMappings,
        leftClusterOffset: CGPointCodable = .zero,
        rightClusterOffset: CGPointCodable = .zero,
        aspectRatioMode: DisplayAspectMode = .fit,
        visualFilterMode: DisplayVisualFilter = .none,
        emulationSpeed: EmulationSpeedMultiplier = .x1
    ) {
        self.directionalMode = directionalMode
        self.joystickDeadzone = joystickDeadzone
        self.overlayOpacity = overlayOpacity
        self.overlayScale = overlayScale
        self.hapticFeedbackEnabled = hapticFeedbackEnabled
        self.showShoulderButtons = showShoulderButtons
        self.showFPSOverlay = showFPSOverlay
        self.turboButtons = turboButtons
        self.turboRateHz = turboRateHz
        self.keyMappings = keyMappings
        self.leftClusterOffset = leftClusterOffset
        self.rightClusterOffset = rightClusterOffset
        self.aspectRatioMode = aspectRatioMode
        self.visualFilterMode = visualFilterMode
        self.emulationSpeed = emulationSpeed
    }

    public static let defaultVNMappings: [GamepadControlID: EmulatorKeyBinding] = [
        .btnA: .actionConfirm,
        .btnB: .actionCancel,
        .btnX: .actionAuto,
        .btnY: .actionHideUI,
        .btnL: .actionQuickSave,
        .btnR: .actionSkipHold,
        .btnStart: .actionBacklog,
        .btnSelect: .actionQuickLoad
    ]

    public static let defaultRPGMappings: [GamepadControlID: EmulatorKeyBinding] = [
        .btnA: .enter,
        .btnB: .escape,
        .btnX: .shift,
        .btnY: .space,
        .btnL: .actionQuickSave,
        .btnR: .actionFastForwardToggle,
        .btnStart: .escape,
        .btnSelect: .pageUp
    ]

    public static let defaultArcadeMappings: [GamepadControlID: EmulatorKeyBinding] = [
        .btnA: .keyZ,
        .btnB: .keyX,
        .btnX: .keyC,
        .btnY: .shift,
        .btnL: .keyQ,
        .btnR: .keyE,
        .btnStart: .enter,
        .btnSelect: .escape
    ]

    public func binding(for control: GamepadControlID) -> EmulatorKeyBinding {
        keyMappings[control] ?? Self.defaultRPGMappings[control] ?? .enter
    }

    public mutating func applyPreset(_ preset: GamepadLayoutPreset) {
        let target = Self.preset(preset)
        directionalMode = target.directionalMode
        showShoulderButtons = target.showShoulderButtons
        turboButtons = target.turboButtons
        turboRateHz = target.turboRateHz
        keyMappings = target.keyMappings
        leftClusterOffset = .zero
        rightClusterOffset = .zero
    }

    public static func preset(_ preset: GamepadLayoutPreset) -> EmulatorControlProfile {
        switch preset {
        case .galgameVN:
            return EmulatorControlProfile(
                directionalMode: .dpad,
                joystickDeadzone: 0.24,
                overlayOpacity: 0.68,
                overlayScale: 0.96,
                hapticFeedbackEnabled: true,
                showShoulderButtons: true,
                turboButtons: [],
                turboRateHz: 10.0,
                keyMappings: defaultVNMappings
            )
        case .rpgClassic:
            return EmulatorControlProfile(
                directionalMode: .analogJoystick,
                joystickDeadzone: 0.22,
                overlayOpacity: 0.74,
                overlayScale: 1.0,
                hapticFeedbackEnabled: true,
                showShoulderButtons: true,
                turboButtons: [],
                turboRateHz: 12.0,
                keyMappings: defaultRPGMappings
            )
        case .actionArcade:
            return EmulatorControlProfile(
                directionalMode: .analogJoystick,
                joystickDeadzone: 0.18,
                overlayOpacity: 0.78,
                overlayScale: 1.04,
                hapticFeedbackEnabled: true,
                showShoulderButtons: true,
                turboButtons: [.btnA, .btnX],
                turboRateHz: 15.0,
                keyMappings: defaultArcadeMappings
            )
        }
    }

    public static func defaultProfile(for engine: EngineType) -> EmulatorControlProfile {
        if engine.defaultVirtualPadEnabled || engine.camp == .tier3Android || engine.camp == .campD {
            return preset(.rpgClassic)
        }
        return preset(.galgameVN)
    }
}
