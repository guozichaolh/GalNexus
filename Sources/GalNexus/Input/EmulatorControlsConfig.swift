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
    case backspace
    case alt
    case home
    case end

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
    case actionPauseToggle
    case actionSoftReset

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
        case .backspace: return "Backspace（退格）"
        case .alt: return "Alt / Option"
        case .home: return "Home"
        case .end: return "End"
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
        case .actionPauseToggle: return "动作：暂停 / 继续"
        case .actionSoftReset: return "动作：软重启游戏"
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
        case .backspace: return "DEL"
        case .alt: return "ALT"
        case .home: return "HOM"
        case .end: return "END"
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
        case .actionPauseToggle: return "暂停"
        case .actionSoftReset: return "重启"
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
        case .backspace: return VirtualKeySpec(label: "DEL", key: "Backspace", code: "Backspace", keyCode: 8, sdlKeyCode: 8)
        case .alt: return VirtualKeySpec(label: "ALT", key: "Alt", code: "AltLeft", keyCode: 18, sdlKeyCode: 0x400000E2)
        case .home: return VirtualKeySpec(label: "HOM", key: "Home", code: "Home", keyCode: 36, sdlKeyCode: 0x4000004A)
        case .end: return VirtualKeySpec(label: "END", key: "End", code: "End", keyCode: 35, sdlKeyCode: 0x4000004D)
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
    case oneHandPortrait

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .galgameVN: return "视觉小说 (VN)"
        case .rpgClassic: return "RPG 摇杆经典"
        case .actionArcade: return "动作全键 + 连发"
        case .oneHandPortrait: return "单手竖屏"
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

public enum RenderResolutionPreset: String, CaseIterable, Codable, Identifiable {
    case auto
    case r480p
    case r540p
    case r720p
    case r900p
    case r1080p
    case r800x600
    case r1024x768
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "默认自动 (1280×720)"
        case .r480p: return "480p 省电 (854×480)"
        case .r540p: return "540p 流畅 (960×540)"
        case .r720p: return "720p 均衡 (1280×720)"
        case .r900p: return "900p 高清 (1600×900)"
        case .r1080p: return "1080p 超清 (1920×1080)"
        case .r800x600: return "4:3 经典 (800×600)"
        case .r1024x768: return "4:3 高清 (1024×768)"
        case .custom: return "自定义分辨率 (≤2048px)"
        }
    }

    public static func clampDimension(_ value: Int, min minVal: Int, max maxVal: Int) -> UInt32 {
        let clamped = Swift.min(Swift.max(value, minVal), maxVal)
        let aligned = clamped & ~1
        return UInt32(Swift.max(aligned, minVal))
    }

    public func dimensions(customWidth: Int, customHeight: Int) -> (width: UInt32, height: UInt32) {
        switch self {
        case .auto, .r720p: return (1280, 720)
        case .r480p: return (854, 480)
        case .r540p: return (960, 540)
        case .r900p: return (1600, 900)
        case .r1080p: return (1920, 1080)
        case .r800x600: return (800, 600)
        case .r1024x768: return (1024, 768)
        case .custom:
            return (
                Self.clampDimension(customWidth, min: 320, max: 2048),
                Self.clampDimension(customHeight, min: 240, max: 2048)
            )
        }
    }
}

public enum DisplayScalingFilter: String, CaseIterable, Codable, Identifiable {
    case linear
    case nearest
    case sharpCAS

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .linear: return "双线性平滑"
        case .nearest: return "像素点对点锐利"
        case .sharpCAS: return "Metal CAS 智能锐化"
        }
    }

    public var shaderMode: Int32 {
        switch self {
        case .linear: return 0
        case .nearest: return 1
        case .sharpCAS: return 2
        }
    }

    public var webRenderingCSS: String {
        switch self {
        case .linear: return "auto"
        case .nearest: return "pixelated"
        case .sharpCAS: return "-webkit-optimize-contrast"
        }
    }
}

public enum FrameRateCap: Int, CaseIterable, Codable, Identifiable {
    case fps30 = 30
    case fps60 = 60
    case fps120 = 120

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .fps30: return "30 FPS 省电"
        case .fps60: return "60 FPS 标准"
        case .fps120: return "120 FPS 高刷"
        }
    }
}

public enum TouchControlMode: String, CaseIterable, Codable, Identifiable {
    case directTouch
    case trackpadMouse

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .directTouch: return "直接触控"
        case .trackpadMouse: return "虚拟鼠标触控板"
        }
    }
}

public struct ColorAdjustmentConfig: Codable, Hashable {
    public var brightness: Double
    public var contrast: Double
    public var saturation: Double
    public var gamma: Double
    public var sharpness: Double

    public static let neutral = ColorAdjustmentConfig()

    public init(
        brightness: Double = 0.0,
        contrast: Double = 1.0,
        saturation: Double = 1.0,
        gamma: Double = 1.0,
        sharpness: Double = 0.65
    ) {
        self.brightness = brightness
        self.contrast = contrast
        self.saturation = saturation
        self.gamma = gamma
        self.sharpness = sharpness
    }

    private enum CodingKeys: String, CodingKey {
        case brightness, contrast, saturation, gamma, sharpness
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? 0.0
        self.contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 1.0
        self.saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 1.0
        self.gamma = try c.decodeIfPresent(Double.self, forKey: .gamma) ?? 1.0
        self.sharpness = try c.decodeIfPresent(Double.self, forKey: .sharpness) ?? 0.65
    }

    public var isNeutral: Bool {
        abs(brightness) < 0.005 &&
            abs(contrast - 1.0) < 0.005 &&
            abs(saturation - 1.0) < 0.005 &&
            abs(gamma - 1.0) < 0.005
    }

    public func clamped() -> ColorAdjustmentConfig {
        ColorAdjustmentConfig(
            brightness: min(max(brightness, -0.35), 0.35),
            contrast: min(max(contrast, 0.6), 1.5),
            saturation: min(max(saturation, 0.0), 1.8),
            gamma: min(max(gamma, 0.7), 1.5),
            sharpness: min(max(sharpness, 0.0), 1.0)
        )
    }
}

public enum AudioLatencyPreset: String, CaseIterable, Codable, Identifiable {
    case low
    case balanced
    case safe

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .low: return "低延迟 (5.8ms)"
        case .balanced: return "均衡 (11.6ms)"
        case .safe: return "防爆音 (23.2ms)"
        }
    }

    public var ioBufferDurationSec: TimeInterval {
        switch self {
        case .low: return 0.0058
        case .balanced: return 0.0116
        case .safe: return 0.0232
        }
    }
}

public struct EmulatorAudioConfig: Codable, Hashable {
    public var volume: Double
    public var isMuted: Bool
    public var latencyPreset: AudioLatencyPreset
    public var mixWithOthers: Bool

    public init(
        volume: Double = 1.0,
        isMuted: Bool = false,
        latencyPreset: AudioLatencyPreset = .balanced,
        mixWithOthers: Bool = false
    ) {
        self.volume = volume
        self.isMuted = isMuted
        self.latencyPreset = latencyPreset
        self.mixWithOthers = mixWithOthers
    }

    private enum CodingKeys: String, CodingKey {
        case volume, isMuted, latencyPreset, mixWithOthers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.volume = min(max(try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1.0, 0.0), 1.0)
        self.isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        self.latencyPreset = try c.decodeIfPresent(AudioLatencyPreset.self, forKey: .latencyPreset) ?? .balanced
        self.mixWithOthers = try c.decodeIfPresent(Bool.self, forKey: .mixWithOthers) ?? false
    }

    public var effectiveGain: Float {
        isMuted ? 0.0 : Float(min(max(volume, 0.0), 1.0))
    }
}

public struct EmulatorMacro: Codable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var steps: [EmulatorKeyBinding]
    public var stepIntervalMs: Int

    public init(
        id: UUID = UUID(),
        name: String,
        steps: [EmulatorKeyBinding],
        stepIntervalMs: Int = 80
    ) {
        self.id = id
        self.name = name
        self.steps = steps
        self.stepIntervalMs = min(max(stepIntervalMs, 30), 500)
    }

    public static let defaultMacros: [EmulatorMacro] = [
        EmulatorMacro(
            id: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
            name: "快存 + 截图",
            steps: [.actionQuickSave, .actionScreenshot],
            stepIntervalMs: 120
        ),
        EmulatorMacro(
            id: UUID(uuidString: "10000000-0000-0000-0000-000000000002")!,
            name: "连点确认 ×3",
            steps: [.actionConfirm, .actionConfirm, .actionConfirm],
            stepIntervalMs: 90
        ),
        EmulatorMacro(
            id: UUID(uuidString: "10000000-0000-0000-0000-000000000003")!,
            name: "藏框 + 截图",
            steps: [.actionHideUI, .actionScreenshot],
            stepIntervalMs: 180
        )
    ]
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
    public static let autoSaveSlotID: Int = 99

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

    // v1.2.0 extended emulator settings
    public var resolutionPreset: RenderResolutionPreset
    public var customResolutionWidth: Int
    public var customResolutionHeight: Int
    public var renderScaleFactor: Double
    public var scalingFilter: DisplayScalingFilter
    public var frameRateCap: FrameRateCap
    public var smartIdlePowerSaver: Bool
    public var touchControlMode: TouchControlMode
    public var trackpadSensitivity: Double
    public var colorAdjustment: ColorAdjustmentConfig
    public var audioConfig: EmulatorAudioConfig
    public var autoSaveOnExit: Bool
    public var autoSaveIntervalMinutes: Int
    public var hookFontSize: Double
    public var hookOverlayOpacity: Double
    public var customMacros: [EmulatorMacro]

    // v1.3.0 quality-of-life settings
    public var preventAutoLock: Bool
    public var screenDimOverlayOpacity: Double
    public var showQuickMacroBar: Bool
    public var leftRightHandSwap: Bool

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
        emulationSpeed: EmulationSpeedMultiplier = .x1,
        resolutionPreset: RenderResolutionPreset = .auto,
        customResolutionWidth: Int = 1280,
        customResolutionHeight: Int = 720,
        renderScaleFactor: Double = 1.0,
        scalingFilter: DisplayScalingFilter = .linear,
        frameRateCap: FrameRateCap = .fps60,
        smartIdlePowerSaver: Bool = true,
        touchControlMode: TouchControlMode = .directTouch,
        trackpadSensitivity: Double = 1.25,
        colorAdjustment: ColorAdjustmentConfig = .neutral,
        audioConfig: EmulatorAudioConfig = EmulatorAudioConfig(),
        autoSaveOnExit: Bool = true,
        autoSaveIntervalMinutes: Int = 3,
        hookFontSize: Double = 15.0,
        hookOverlayOpacity: Double = 0.88,
        customMacros: [EmulatorMacro] = EmulatorMacro.defaultMacros,
        preventAutoLock: Bool = true,
        screenDimOverlayOpacity: Double = 0.0,
        showQuickMacroBar: Bool = false,
        leftRightHandSwap: Bool = false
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
        self.resolutionPreset = resolutionPreset
        self.customResolutionWidth = Int(RenderResolutionPreset.clampDimension(customResolutionWidth, min: 320, max: 2048))
        self.customResolutionHeight = Int(RenderResolutionPreset.clampDimension(customResolutionHeight, min: 240, max: 2048))
        self.renderScaleFactor = min(max(renderScaleFactor, 0.5), 1.5)
        self.scalingFilter = scalingFilter
        self.frameRateCap = frameRateCap
        self.smartIdlePowerSaver = smartIdlePowerSaver
        self.touchControlMode = touchControlMode
        self.trackpadSensitivity = min(max(trackpadSensitivity, 0.5), 3.0)
        self.colorAdjustment = colorAdjustment.clamped()
        self.audioConfig = audioConfig
        self.autoSaveOnExit = autoSaveOnExit
        self.autoSaveIntervalMinutes = max(0, autoSaveIntervalMinutes)
        self.hookFontSize = min(max(hookFontSize, 12.0), 26.0)
        self.hookOverlayOpacity = min(max(hookOverlayOpacity, 0.35), 1.0)
        self.customMacros = customMacros
        self.preventAutoLock = preventAutoLock
        self.screenDimOverlayOpacity = min(max(screenDimOverlayOpacity, 0.0), 0.75)
        self.showQuickMacroBar = showQuickMacroBar
        self.leftRightHandSwap = leftRightHandSwap
    }

    private enum CodingKeys: String, CodingKey {
        case directionalMode
        case joystickDeadzone
        case overlayOpacity
        case overlayScale
        case hapticFeedbackEnabled
        case showShoulderButtons
        case showFPSOverlay
        case turboButtons
        case turboRateHz
        case keyMappings
        case leftClusterOffset
        case rightClusterOffset
        case aspectRatioMode
        case visualFilterMode
        case emulationSpeed
        case resolutionPreset
        case customResolutionWidth
        case customResolutionHeight
        case renderScaleFactor
        case scalingFilter
        case frameRateCap
        case smartIdlePowerSaver
        case touchControlMode
        case trackpadSensitivity
        case colorAdjustment
        case audioConfig
        case autoSaveOnExit
        case autoSaveIntervalMinutes
        case hookFontSize
        case hookOverlayOpacity
        case customMacros
        case preventAutoLock
        case screenDimOverlayOpacity
        case showQuickMacroBar
        case leftRightHandSwap
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.directionalMode = try c.decodeIfPresent(DirectionalInputMode.self, forKey: .directionalMode) ?? .analogJoystick
        self.joystickDeadzone = try c.decodeIfPresent(Double.self, forKey: .joystickDeadzone) ?? 0.22
        self.overlayOpacity = try c.decodeIfPresent(Double.self, forKey: .overlayOpacity) ?? 0.72
        self.overlayScale = try c.decodeIfPresent(Double.self, forKey: .overlayScale) ?? 1.0
        self.hapticFeedbackEnabled = try c.decodeIfPresent(Bool.self, forKey: .hapticFeedbackEnabled) ?? true
        self.showShoulderButtons = try c.decodeIfPresent(Bool.self, forKey: .showShoulderButtons) ?? true
        self.showFPSOverlay = try c.decodeIfPresent(Bool.self, forKey: .showFPSOverlay) ?? false
        self.turboButtons = try c.decodeIfPresent(Set<GamepadControlID>.self, forKey: .turboButtons) ?? []
        self.turboRateHz = try c.decodeIfPresent(Double.self, forKey: .turboRateHz) ?? 12.0
        self.keyMappings = try c.decodeIfPresent([GamepadControlID: EmulatorKeyBinding].self, forKey: .keyMappings) ?? Self.defaultRPGMappings
        self.leftClusterOffset = try c.decodeIfPresent(CGPointCodable.self, forKey: .leftClusterOffset) ?? .zero
        self.rightClusterOffset = try c.decodeIfPresent(CGPointCodable.self, forKey: .rightClusterOffset) ?? .zero
        self.aspectRatioMode = try c.decodeIfPresent(DisplayAspectMode.self, forKey: .aspectRatioMode) ?? .fit
        self.visualFilterMode = try c.decodeIfPresent(DisplayVisualFilter.self, forKey: .visualFilterMode) ?? .none
        self.emulationSpeed = try c.decodeIfPresent(EmulationSpeedMultiplier.self, forKey: .emulationSpeed) ?? .x1

        self.resolutionPreset = try c.decodeIfPresent(RenderResolutionPreset.self, forKey: .resolutionPreset) ?? .auto
        let rawW = try c.decodeIfPresent(Int.self, forKey: .customResolutionWidth) ?? 1280
        let rawH = try c.decodeIfPresent(Int.self, forKey: .customResolutionHeight) ?? 720
        self.customResolutionWidth = Int(RenderResolutionPreset.clampDimension(rawW, min: 320, max: 2048))
        self.customResolutionHeight = Int(RenderResolutionPreset.clampDimension(rawH, min: 240, max: 2048))
        self.renderScaleFactor = min(max(try c.decodeIfPresent(Double.self, forKey: .renderScaleFactor) ?? 1.0, 0.5), 1.5)
        self.scalingFilter = try c.decodeIfPresent(DisplayScalingFilter.self, forKey: .scalingFilter) ?? .linear
        self.frameRateCap = try c.decodeIfPresent(FrameRateCap.self, forKey: .frameRateCap) ?? .fps60
        self.smartIdlePowerSaver = try c.decodeIfPresent(Bool.self, forKey: .smartIdlePowerSaver) ?? true
        self.touchControlMode = try c.decodeIfPresent(TouchControlMode.self, forKey: .touchControlMode) ?? .directTouch
        self.trackpadSensitivity = min(max(try c.decodeIfPresent(Double.self, forKey: .trackpadSensitivity) ?? 1.25, 0.5), 3.0)
        self.colorAdjustment = (try c.decodeIfPresent(ColorAdjustmentConfig.self, forKey: .colorAdjustment) ?? .neutral).clamped()
        self.audioConfig = try c.decodeIfPresent(EmulatorAudioConfig.self, forKey: .audioConfig) ?? EmulatorAudioConfig()
        self.autoSaveOnExit = try c.decodeIfPresent(Bool.self, forKey: .autoSaveOnExit) ?? true
        self.autoSaveIntervalMinutes = max(0, try c.decodeIfPresent(Int.self, forKey: .autoSaveIntervalMinutes) ?? 3)
        self.hookFontSize = min(max(try c.decodeIfPresent(Double.self, forKey: .hookFontSize) ?? 15.0, 12.0), 26.0)
        self.hookOverlayOpacity = min(max(try c.decodeIfPresent(Double.self, forKey: .hookOverlayOpacity) ?? 0.88, 0.35), 1.0)
        self.customMacros = try c.decodeIfPresent([EmulatorMacro].self, forKey: .customMacros) ?? EmulatorMacro.defaultMacros
        self.preventAutoLock = try c.decodeIfPresent(Bool.self, forKey: .preventAutoLock) ?? true
        self.screenDimOverlayOpacity = min(max(try c.decodeIfPresent(Double.self, forKey: .screenDimOverlayOpacity) ?? 0.0, 0.0), 0.75)
        self.showQuickMacroBar = try c.decodeIfPresent(Bool.self, forKey: .showQuickMacroBar) ?? false
        self.leftRightHandSwap = try c.decodeIfPresent(Bool.self, forKey: .leftRightHandSwap) ?? false
    }

    public func resolvedViewportDimensions() -> (width: UInt32, height: UInt32) {
        resolutionPreset.dimensions(customWidth: customResolutionWidth, customHeight: customResolutionHeight)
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
        case .oneHandPortrait:
            return EmulatorControlProfile(
                directionalMode: .dpad,
                joystickDeadzone: 0.24,
                overlayOpacity: 0.70,
                overlayScale: 0.86,
                hapticFeedbackEnabled: true,
                showShoulderButtons: false,
                turboButtons: [],
                turboRateHz: 10.0,
                keyMappings: defaultVNMappings,
                leftClusterOffset: CGPointCodable(x: 10, y: -12),
                rightClusterOffset: CGPointCodable(x: 8, y: -12),
                showQuickMacroBar: true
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
