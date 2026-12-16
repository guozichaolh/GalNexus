import Foundation

public enum GalTouchAction: String, CaseIterable, Codable, Identifiable {
    case none
    case confirm
    case cancelMenu
    case backlog
    case skipHold
    case hideUIToggle
    case autoToggle
    case screenshot

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "禁用"
        case .confirm: return "左键 / 确认推进"
        case .cancelMenu: return "右键 / 返回菜单"
        case .backlog: return "打开履历 (Backlog)"
        case .skipHold: return "长按快进 (Skip)"
        case .hideUIToggle: return "隐藏 / 显示对话框"
        case .autoToggle: return "切换自动播放 (Auto)"
        case .screenshot: return "截图保存"
        }
    }
}

public enum ScreenOrientationLock: String, CaseIterable, Codable, Identifiable {
    case auto
    case landscape
    case portrait

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动旋转"
        case .landscape: return "锁定横屏"
        case .portrait: return "锁定竖屏"
        }
    }
}

public struct GestureConfig: Codable, Hashable {
    public var singleFingerTap: GalTouchAction
    public var twoFingerTap: GalTouchAction
    public var twoFingerSwipeDown: GalTouchAction
    public var longPress: GalTouchAction
    public var threeFingerTap: GalTouchAction
    public var longPressDurationSec: Double
    public var showVirtualPad: Bool
    public var respectSafeArea: Bool
    public var orientationLock: ScreenOrientationLock

    public init(
        singleFingerTap: GalTouchAction = .confirm,
        twoFingerTap: GalTouchAction = .cancelMenu,
        twoFingerSwipeDown: GalTouchAction = .backlog,
        longPress: GalTouchAction = .skipHold,
        threeFingerTap: GalTouchAction = .hideUIToggle,
        longPressDurationSec: Double = 0.45,
        showVirtualPad: Bool = false,
        respectSafeArea: Bool = false,
        orientationLock: ScreenOrientationLock = .auto
    ) {
        self.singleFingerTap = singleFingerTap
        self.twoFingerTap = twoFingerTap
        self.twoFingerSwipeDown = twoFingerSwipeDown
        self.longPress = longPress
        self.threeFingerTap = threeFingerTap
        self.longPressDurationSec = longPressDurationSec
        self.showVirtualPad = showVirtualPad
        self.respectSafeArea = respectSafeArea
        self.orientationLock = orientationLock
    }

    public static func defaultConfig(for engine: EngineType) -> GestureConfig {
        GestureConfig(
            singleFingerTap: .confirm,
            twoFingerTap: .cancelMenu,
            twoFingerSwipeDown: .backlog,
            longPress: .skipHold,
            threeFingerTap: .hideUIToggle,
            longPressDurationSec: 0.45,
            showVirtualPad: engine.defaultVirtualPadEnabled,
            respectSafeArea: false,
            orientationLock: engine.camp == .campA ? .auto : .landscape
        )
    }
}
