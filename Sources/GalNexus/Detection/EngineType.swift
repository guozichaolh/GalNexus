import Foundation

public enum EngineCamp: String, CaseIterable, Codable, Identifiable {
    case campA = "A"
    case campB = "B"
    case campC = "C"
    case campD = "D"
    case campE = "E"
    case tier2Win32 = "T2"
    case tier3Android = "T3"
    case reserved = "R"
    case unknown = "U"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .campA: return "阵营 A · HTML5 / Web"
        case .campB: return "阵营 B · 开源主流核心"
        case .campC: return "阵营 C · 日系经典厂牌"
        case .campD: return "阵营 D · 同人 RPG / ADV"
        case .campE: return "阵营 E · 商业逆向核心"
        case .tier2Win32: return "Tier 2 · 无系统 Win32"
        case .tier3Android: return "Tier 3 · 轻量化 Android"
        case .reserved: return "预留扩展核心槽位"
        case .unknown: return "未识别"
        }
    }
}

public enum EngineType: String, CaseIterable, Codable, Identifiable {
    /* Camp A: HTML5 / Web */
    case tyranoscript
    case rpgMakerMV
    case rpgMakerMZ
    case webgal
    case monogatari
    case twine
    case lightVNWeb
    case constructHTML5

    /* Camp B: Open-Source Cross-Platform */
    case onscripter
    case ponscripter
    case kirikiri2
    case kirikiriZ
    case renpy
    case vnds

    /* Camp C: Classic Japanese Studio */
    case realLive
    case avg32
    case aliceSoftSys3
    case aliceSoftSys4

    /* Camp D: Native RPG / ADV */
    case rpgMaker2k2k3
    case rpgMakerXPVXVXA

    /* Camp E: Commercial Reverse-Engineered */
    case artemis
    case catSystem2
    case bgiEthornell
    case siglus
    case yuris

    /* Reserved Extension Slots */
    case majiro
    case qlie
    case nexas
    case entisGLS
    case lucaSystem
    case advHD
    case wolfRPG

    /* Tier 2 (Phase 7) & Tier 3 (Phase 8) Systemless Targets */
    case windowsPE
    case androidUnity
    case androidGodot
    case androidNativeAPK

    case unknown

    public var id: String { rawValue }

    public var camp: EngineCamp {
        switch self {
        case .tyranoscript, .rpgMakerMV, .rpgMakerMZ, .webgal, .monogatari, .twine, .lightVNWeb, .constructHTML5:
            return .campA
        case .onscripter, .ponscripter, .kirikiri2, .kirikiriZ, .renpy, .vnds:
            return .campB
        case .realLive, .avg32, .aliceSoftSys3, .aliceSoftSys4:
            return .campC
        case .rpgMaker2k2k3, .rpgMakerXPVXVXA:
            return .campD
        case .artemis, .catSystem2, .bgiEthornell, .siglus, .yuris:
            return .campE
        case .majiro, .qlie, .nexas, .entisGLS, .lucaSystem, .advHD, .wolfRPG:
            return .reserved
        case .windowsPE:
            return .tier2Win32
        case .androidUnity, .androidGodot, .androidNativeAPK:
            return .tier3Android
        case .unknown:
            return .unknown
        }
    }

    public var displayName: String {
        switch self {
        case .tyranoscript: return "TyranoScript / TyranoBuilder"
        case .rpgMakerMV: return "RPG Maker MV (Web)"
        case .rpgMakerMZ: return "RPG Maker MZ (Web)"
        case .webgal: return "WebGAL"
        case .monogatari: return "Monogatari"
        case .twine: return "Twine HTML5"
        case .lightVNWeb: return "Light.vn (Web)"
        case .constructHTML5: return "Construct HTML5"
        case .onscripter: return "NScripter / ONScripter"
        case .ponscripter: return "Ponscripter"
        case .kirikiri2: return "KiriKiri2 (吉里吉里2)"
        case .kirikiriZ: return "KiriKiriZ (吉里吉里Z)"
        case .renpy: return "Ren'Py"
        case .vnds: return "VNDS"
        case .realLive: return "RealLive"
        case .avg32: return "AVG32"
        case .aliceSoftSys3: return "AliceSoft System 3.x"
        case .aliceSoftSys4: return "AliceSoft System 4.x"
        case .rpgMaker2k2k3: return "RPG Maker 2000 / 2003"
        case .rpgMakerXPVXVXA: return "RPG Maker XP / VX / VX Ace"
        case .artemis: return "Artemis Engine"
        case .catSystem2: return "CatSystem2"
        case .bgiEthornell: return "BGI / Ethornell"
        case .siglus: return "SiglusEngine"
        case .yuris: return "YU-RIS"
        case .majiro: return "Majiro (预留)"
        case .qlie: return "QLIE (预留)"
        case .nexas: return "NeXAS (预留)"
        case .entisGLS: return "EntisGLS (预留)"
        case .lucaSystem: return "Luca System (预留)"
        case .advHD: return "AdvHD (预留)"
        case .wolfRPG: return "WOLF RPG Editor (预留)"
        case .windowsPE: return "Windows 闭源 PE (GalWin32Core)"
        case .androidUnity: return "Android Unity (GalDroidCore)"
        case .androidGodot: return "Android Godot (GalDroidCore)"
        case .androidNativeAPK: return "Android 原生 APK (GalDroidCore)"
        case .unknown: return "未知引擎"
        }
    }

    public var shortBadge: String {
        switch self {
        case .tyranoscript: return "Tyrano"
        case .rpgMakerMV: return "RMMV"
        case .rpgMakerMZ: return "RMMZ"
        case .webgal: return "WebGAL"
        case .monogatari: return "Monogatari"
        case .twine: return "Twine"
        case .lightVNWeb: return "Light.vn"
        case .constructHTML5: return "Construct"
        case .onscripter: return "ONS"
        case .ponscripter: return "PONS"
        case .kirikiri2: return "KRKR2"
        case .kirikiriZ: return "KRKRZ"
        case .renpy: return "Ren'Py"
        case .vnds: return "VNDS"
        case .realLive: return "RealLive"
        case .avg32: return "AVG32"
        case .aliceSoftSys3: return "Sys3"
        case .aliceSoftSys4: return "Sys4"
        case .rpgMaker2k2k3: return "RM2K/3"
        case .rpgMakerXPVXVXA: return "RGSS"
        case .artemis: return "Artemis"
        case .catSystem2: return "CS2"
        case .bgiEthornell: return "BGI"
        case .siglus: return "Siglus"
        case .yuris: return "YU-RIS"
        case .majiro: return "Majiro"
        case .qlie: return "QLIE"
        case .nexas: return "NeXAS"
        case .entisGLS: return "Entis"
        case .lucaSystem: return "Luca"
        case .advHD: return "AdvHD"
        case .wolfRPG: return "WOLF"
        case .windowsPE: return "Win32"
        case .androidUnity: return "Unity"
        case .androidGodot: return "Godot"
        case .androidNativeAPK: return "APK"
        case .unknown: return "Unknown"
        }
    }

    public var isPlayableInCurrentBuild: Bool {
        camp == .campA ||
        self == .onscripter ||
        self == .ponscripter ||
        self == .vnds ||
        self == .kirikiri2 ||
        self == .kirikiriZ ||
        self == .renpy ||
        self == .realLive ||
        self == .avg32 ||
        self == .aliceSoftSys3 ||
        self == .aliceSoftSys4 ||
        self == .rpgMaker2k2k3 ||
        self == .rpgMakerXPVXVXA ||
        self == .artemis ||
        self == .catSystem2 ||
        self == .bgiEthornell ||
        self == .siglus ||
        self == .yuris ||
        self == .windowsPE ||
        self == .androidUnity ||
        self == .androidGodot ||
        self == .androidNativeAPK
    }

    public var targetPhaseLabel: String {
        switch camp {
        case .campA: return "Phase 1 · 已就绪"
        case .campB:
            switch self {
            case .onscripter, .ponscripter, .vnds: return "Phase 2 · 已就绪"
            case .kirikiri2, .kirikiriZ: return "Phase 3 · 已就绪"
            case .renpy: return "Phase 4 · 已就绪"
            default: return "Phase 2"
            }
        case .campC, .campD:
            return "Phase 5 · 已就绪"
        case .campE:
            return "Phase 6 · 已就绪"
        case .reserved: return "Phase 6"
        case .tier2Win32: return "Phase 7 · 已就绪"
        case .tier3Android: return "Phase 8 · 已就绪"
        case .unknown: return "请手动指定引擎"
        }
    }

    public var defaultCoreID: String {
        switch self {
        case .tyranoscript, .rpgMakerMV, .rpgMakerMZ, .webgal, .monogatari, .twine, .lightVNWeb, .constructHTML5:
            return "galnexus.wkwebview.camp_a"
        case .onscripter: return "galnexus.core.onscripter"
        case .ponscripter: return "galnexus.core.ponscripter"
        case .vnds: return "galnexus.core.vnds"
        case .kirikiri2, .kirikiriZ: return "galnexus.krkrsdl2"
        case .renpy: return "galnexus.renpy"
        case .realLive: return "galnexus.rlvm"
        case .avg32: return "galnexus.avg32"
        case .aliceSoftSys3: return "galnexus.xsystem35"
        case .aliceSoftSys4: return "galnexus.xsystem4"
        case .rpgMaker2k2k3: return "galnexus.easyrpg"
        case .rpgMakerXPVXVXA: return "galnexus.mkxp_z"
        case .artemis: return "galnexus.artemis"
        case .catSystem2: return "galnexus.catsystem2"
        case .bgiEthornell: return "galnexus.ethornell"
        case .siglus: return "galnexus.siglus"
        case .yuris: return "galnexus.yuris"
        case .windowsPE: return "galnexus.win32"
        case .androidUnity, .androidGodot, .androidNativeAPK: return "galnexus.droid"
        default: return "galnexus.unassigned"
        }
    }

    public var jitRoleDescription: String {
        switch self {
        case .tyranoscript, .rpgMakerMV, .rpgMakerMZ, .webgal, .monogatari, .twine, .lightVNWeb, .constructHTML5:
            return "直接由 iOS WKWebView 原生 JS JIT 驱动（免额外配置）"
        case .onscripter, .ponscripter:
            return "NSLua 扩展脚本支持可选 LuaJIT（无 JIT 走高速 ASM 解释器）"
        case .kirikiri2, .kirikiriZ:
            return "WAMR XP3 解密插件支持可选 Fast-JIT（无 JIT 走解释器）"
        case .renpy:
            return "默认 CPython 解释器；预留 CPython 3.13+ 实验性 JIT 开关"
        case .rpgMakerXPVXVXA:
            return "默认 Ruby MRI；有 JIT 时按需激活 YJIT"
        case .artemis:
            return "Artemis Lua 引擎默认激活 LuaJIT Trace 编译器（无 JIT 自动回退高速 ASM 解释器）"
        case .windowsPE:
            return "Tier 2 (Phase 7): x86/x86_64→ARM64 JIT 主路径 + 解释兜底与 Win32 HLE"
        case .androidUnity, .androidGodot, .androidNativeAPK:
            return "Tier 3 (Phase 8): arm64-v8a XNU 直通 + DEX AOT/JIT + dynarmic ARM32 JIT"
        default:
            return "纯原生解释/渲染核心（免 JIT 满速运行）"
        }
    }

    public var defaultVirtualPadEnabled: Bool {
        self == .rpgMakerMV || self == .rpgMakerMZ || self == .rpgMaker2k2k3 || self == .rpgMakerXPVXVXA
    }
}
