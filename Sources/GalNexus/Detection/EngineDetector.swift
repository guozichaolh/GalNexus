import Foundation
import GalCoreABI

public struct EngineDetectionResult: Equatable {
    public let engine: EngineType
    public let confidence: Double
    public let evidence: [String]
    public let variantHint: String?
    public let webEntryRelativePath: String?
    public let isAPKHijack: Bool
    public let apkPayloadSubpath: String?

    public init(
        engine: EngineType,
        confidence: Double,
        evidence: [String],
        variantHint: String? = nil,
        webEntryRelativePath: String? = nil,
        isAPKHijack: Bool = false,
        apkPayloadSubpath: String? = nil
    ) {
        self.engine = engine
        self.confidence = confidence
        self.evidence = evidence
        self.variantHint = variantHint
        self.webEntryRelativePath = webEntryRelativePath
        self.isAPKHijack = isAPKHijack
        self.apkPayloadSubpath = apkPayloadSubpath
    }
}

private final class APKEntryScanContext {
    var entries: [String] = []
    let maxEntries = 8000
}

private func galSwiftVisitArchiveEntry(
    entryPathUTF8: UnsafePointer<CChar>?,
    isDir: Bool,
    uncompressedSize: UInt64,
    userdata: UnsafeMutableRawPointer?
) -> Bool {
    guard let entryPathUTF8, let userdata else { return true }
    let ctx = Unmanaged<APKEntryScanContext>.fromOpaque(userdata).takeUnretainedValue()
    let path = String(cString: entryPathUTF8)
    ctx.entries.append(isDir && !path.hasSuffix("/") ? "\(path)/" : path)
    return ctx.entries.count < ctx.maxEntries
}

public enum EngineDetector {
    private static let xp3Magic: [UInt8] = [0x58, 0x50, 0x33, 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67, 0x01]

    public static func detect(at rootURL: URL) -> EngineDetectionResult {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDir) else {
            return EngineDetectionResult(engine: .unknown, confidence: 0, evidence: ["路径不存在"])
        }

        // Single standalone HTML or APK/XAPK archive
        if !isDir.boolValue {
            let ext = rootURL.pathExtension.lowercased()
            if ext == "apk" || ext == "xapk" {
                return detectAPK(at: rootURL)
            }
            if ["html", "htm"].contains(ext),
               let head = readTextPrefix(url: rootURL, maxBytes: 8192) {
                let lower = head.lowercased()
                if lower.contains("<tw-storydata") || lower.contains("twine") {
                    return EngineDetectionResult(
                        engine: .twine,
                        confidence: 0.96,
                        evidence: ["独立 HTML 文件包含 <tw-storydata> 标签"],
                        webEntryRelativePath: rootURL.lastPathComponent
                    )
                }
                return EngineDetectionResult(
                    engine: .webgal,
                    confidence: 0.55,
                    evidence: ["独立 HTML 文件入口"],
                    webEntryRelativePath: rootURL.lastPathComponent
                )
            }
            return EngineDetectionResult(engine: .unknown, confidence: 0, evidence: ["非目录或不支持的入口文件"])
        }

        let index = scanDirectoryIndex(rootURL: rootURL)

        // 1. Check Camp B/C/D/E binary/magic signatures with strong specificity first
        if let res = detectNativeEngines(rootURL: rootURL, index: index) {
            return res
        }

        // 2. Check Camp A (HTML5 / Web) engines in root and www/
        if let res = detectWebEngines(rootURL: rootURL, index: index) {
            return res
        }

        // 3. Fallback: Tier 2 closed-source Windows PE (.exe with MZ header)
        if let res = detectWindowsPE(index: index) {
            return res
        }

        // 4. Fallback: Tier 3 True-Android APK directory (Clean mmap base.apk or unpacked APK)
        if let res = detectAndroidDirectory(index: index) {
            return res
        }

        return EngineDetectionResult(engine: .unknown, confidence: 0.0, evidence: ["未命中已知引擎目录或文件头魔数"])
    }

    public static func detectAPK(at apkURL: URL) -> EngineDetectionResult {
        let ctx = APKEntryScanContext()
        let opaque = Unmanaged.passUnretained(ctx).toOpaque()
        var errBuf = [CChar](repeating: 0, count: 256)
        let rc = apkURL.path.withCString { cPath in
            errBuf.withUnsafeMutableBufferPointer { errPtr in
                gal_archive_list_entries(cPath, nil, galSwiftVisitArchiveEntry, opaque, errPtr.baseAddress, errPtr.count)
            }
        }
        if rc != GAL_OK && ctx.entries.isEmpty {
            let msg = String(cString: errBuf)
            return EngineDetectionResult(
                engine: .androidNativeAPK,
                confidence: 0.5,
                evidence: ["APK 归档流式扫描失败: \(msg)"]
            )
        }
        return detectArchiveEntries(ctx.entries)
    }

    public static func detectArchiveEntries(_ entryPaths: [String]) -> EngineDetectionResult {
        let lowerPaths = entryPaths.map { $0.replacingOccurrences(of: "\\", with: "/").lowercased() }
        let fileSet = Set(lowerPaths)

        let hasArm64 = lowerPaths.contains { $0.contains("lib/arm64-v8a/") }
        let hasArm32 = lowerPaths.contains { $0.contains("lib/armeabi-v7a/") || $0.contains("lib/armeabi/") }
        let abiHint = hasArm64 ? "arm64-v8a" : (hasArm32 ? "armeabi-v7a (需 ARM32 JIT)" : "纯 DEX / 资源包")

        // Tier 1 Smart Hijack: Camp A Web engines wrapped inside Cordova/Capacitor/WebView APK
        let webPrefixes = ["assets/www/", "assets/", ""]
        for prefix in webPrefixes {
            let hasIndex = fileSet.contains("\(prefix)index.html") || fileSet.contains("\(prefix)index.htm")
            guard hasIndex else { continue }
            let subRoot = prefix.isEmpty ? "" : String(prefix.dropLast())

            if fileSet.contains("\(prefix)js/rmmz_core.js") {
                return EngineDetectionResult(
                    engine: .rpgMakerMZ,
                    confidence: 0.99,
                    evidence: ["Tier 1 APK 劫持：识别到 \(prefix)js/rmmz_core.js，可剥离直送原生 WKWebView"],
                    variantHint: "APK 套壳剥离 (RMMZ)",
                    webEntryRelativePath: "index.html",
                    isAPKHijack: true,
                    apkPayloadSubpath: subRoot
                )
            }
            if fileSet.contains("\(prefix)js/rpg_core.js") {
                return EngineDetectionResult(
                    engine: .rpgMakerMV,
                    confidence: 0.99,
                    evidence: ["Tier 1 APK 劫持：识别到 \(prefix)js/rpg_core.js，可剥离直送原生 WKWebView"],
                    variantHint: "APK 套壳剥离 (RMMV)",
                    webEntryRelativePath: "index.html",
                    isAPKHijack: true,
                    apkPayloadSubpath: subRoot
                )
            }
            if lowerPaths.contains(where: { $0.hasPrefix("\(prefix)tyrano/") || $0.hasPrefix("\(prefix)data/scenario/") }) {
                return EngineDetectionResult(
                    engine: .tyranoscript,
                    confidence: 0.98,
                    evidence: ["Tier 1 APK 劫持：识别到 \(prefix)tyrano/，可剥离直送原生 WKWebView"],
                    variantHint: "APK 套壳剥离 (Tyrano)",
                    webEntryRelativePath: "index.html",
                    isAPKHijack: true,
                    apkPayloadSubpath: subRoot
                )
            }
            if fileSet.contains("\(prefix)game/config.txt") {
                return EngineDetectionResult(
                    engine: .webgal,
                    confidence: 0.97,
                    evidence: ["Tier 1 APK 劫持：识别到 \(prefix)game/config.txt，可剥离直送原生 WKWebView"],
                    variantHint: "APK 套壳剥离 (WebGAL)",
                    webEntryRelativePath: "index.html",
                    isAPKHijack: true,
                    apkPayloadSubpath: subRoot
                )
            }
        }

        // Tier 1 Smart Hijack: Camp B-E Native VN Engines wrapped inside Android APK
        let hasKrkrAssets = lowerPaths.contains(where: {
            ($0.hasPrefix("assets/") && $0.hasSuffix(".xp3")) ||
            $0 == "assets/startup.tjs" ||
            $0 == "assets/data/startup.tjs" ||
            $0.hasPrefix("assets/content-data/") ||
            $0.contains("libkrkr") ||
            $0.contains("libtvp")
        })
        if hasKrkrAssets {
            let hasSubData = lowerPaths.contains(where: {
                $0.hasPrefix("assets/data/startup.tjs") ||
                ($0.hasPrefix("assets/data/") && $0.hasSuffix(".xp3"))
            })
            let isZ = lowerPaths.contains(where: { $0.contains("krkrz") })
            return EngineDetectionResult(
                engine: isZ ? .kirikiriZ : .kirikiri2,
                confidence: 0.97,
                evidence: ["Tier 1 APK 劫持：检测到 XP3 封包 / startup.tjs 或 Kirikiroid 运行库"],
                variantHint: hasSubData ? "APK 套壳劫持 (KiriKiri data/)" : "APK 套壳劫持 (KiriKiri)",
                isAPKHijack: true,
                apkPayloadSubpath: hasSubData ? "assets/data" : "assets"
            )
        }
        if lowerPaths.contains(where: {
            $0.hasPrefix("assets/renpy/") ||
            $0.hasPrefix("assets/x-game/") ||
            $0.hasPrefix("assets/x-renpy/") ||
            $0.contains("librenpython.so") ||
            ($0.hasPrefix("assets/game/") && ($0.hasSuffix(".rpa") || $0.hasSuffix(".rpyc") || $0.hasSuffix(".rpy")))
        }) {
            let isRaptX = lowerPaths.contains(where: { $0.hasPrefix("assets/x-game/") || $0.hasPrefix("assets/x-renpy/") })
            return EngineDetectionResult(
                engine: .renpy,
                confidence: 0.98,
                evidence: ["Tier 1 APK 劫持：检测到 Ren'Py 资源 / RAPT x-game 或 librenpython.so"],
                variantHint: isRaptX ? "APK 套壳劫持 (Ren'Py RAPT)" : "APK 套壳劫持 (Ren'Py)",
                isAPKHijack: true,
                apkPayloadSubpath: "assets"
            )
        }
        if lowerPaths.contains(where: { $0 == "assets/0.txt" || $0 == "assets/arc.nsa" || $0 == "assets/nscript.dat" || $0.contains("libonscripter") }) {
            return EngineDetectionResult(
                engine: .onscripter,
                confidence: 0.96,
                evidence: ["Tier 1 APK 劫持：检测到 ONScripter 脚本或 libonscripter.so"],
                variantHint: "APK 套壳劫持 (ONS)",
                isAPKHijack: true,
                apkPayloadSubpath: "assets"
            )
        }
        if lowerPaths.contains(where: { ($0.hasPrefix("assets/") && $0.hasSuffix(".pfs")) || $0.contains("libartemis") }) {
            return EngineDetectionResult(
                engine: .artemis,
                confidence: 0.96,
                evidence: ["Tier 1 APK 劫持：检测到 Artemis .pfs 封包或 libartemis.so"],
                variantHint: "APK 套壳劫持 (Artemis)",
                isAPKHijack: true,
                apkPayloadSubpath: "assets"
            )
        }
        if lowerPaths.contains(where: { $0.contains("libeasyrpg") || $0.hasSuffix("rpg_rt.ldb") }) {
            return EngineDetectionResult(
                engine: .rpgMaker2k2k3,
                confidence: 0.96,
                evidence: ["Tier 1 APK 劫持：检测到 EasyRPG 运行库或 RPG_RT.ldb"],
                variantHint: "APK 套壳劫持 (EasyRPG)",
                isAPKHijack: true,
                apkPayloadSubpath: "assets"
            )
        }
        if lowerPaths.contains(where: { $0.hasPrefix("assets/") && $0.hasSuffix("gameexe.ini") }) {
            let isAvg32 = lowerPaths.contains(where: {
                $0.hasPrefix("assets/pdt/") || ($0.hasPrefix("assets/") && $0.contains("seen.txt") && !$0.hasPrefix("assets/g00/"))
            }) && !lowerPaths.contains(where: { $0.hasPrefix("assets/g00/") })
            let eng: EngineType = isAvg32 ? .avg32 : .realLive
            return EngineDetectionResult(
                engine: eng,
                confidence: 0.95,
                evidence: ["Tier 1 APK 劫持：检测到 Gameexe.ini 资源目录"],
                variantHint: isAvg32 ? "APK 套壳劫持 (AVG32)" : "APK 套壳劫持 (RealLive)",
                isAPKHijack: true,
                apkPayloadSubpath: "assets"
            )
        }
        if lowerPaths.contains(where: {
            $0.contains("libxsystem35") ||
            ($0.hasPrefix("assets/") && ($0.hasSuffix("sa.ald") || $0.hasSuffix("ga.ald")))
        }) {
            return EngineDetectionResult(
                engine: .aliceSoftSys3,
                confidence: 0.96,
                evidence: ["Tier 1 APK 劫持：检测到 AliceSoft System 3.x .ALD 封包或 libxsystem35.so"],
                variantHint: "APK 套壳劫持 (XSystem35)",
                isAPKHijack: true,
                apkPayloadSubpath: "assets"
            )
        }
        if lowerPaths.contains(where: {
            $0.contains("libxsystem4") ||
            ($0.hasPrefix("assets/") && ($0.hasSuffix("system40.ini") || $0.hasSuffix(".ain") || $0.hasSuffix(".afa")))
        }) {
            return EngineDetectionResult(
                engine: .aliceSoftSys4,
                confidence: 0.97,
                evidence: ["Tier 1 APK 劫持：检测到 AliceSoft System 4.x (.ain / .afa / System40.ini) 或 libxsystem4.so"],
                variantHint: "APK 套壳劫持 (xsystem4 + ANGLE Metal)",
                isAPKHijack: true,
                apkPayloadSubpath: "assets"
            )
        }
        if lowerPaths.contains(where: {
            $0.contains("libmkxp") ||
            ($0.hasPrefix("assets/") && (
                $0.hasSuffix("game.rgssad") ||
                $0.hasSuffix("game.rgss2a") ||
                $0.hasSuffix("game.rgss3a") ||
                $0.hasSuffix("scripts.rxdata") ||
                $0.hasSuffix("scripts.rvdata") ||
                $0.hasSuffix("scripts.rvdata2")
            ))
        }) {
            return EngineDetectionResult(
                engine: .rpgMakerXPVXVXA,
                confidence: 0.97,
                evidence: ["Tier 1 APK 劫持：检测到 RPG Maker XP/VX/VX Ace RGSS 封包或 libmkxp.so"],
                variantHint: "APK 套壳劫持 (mkxp-z + Ruby 3.3 YJIT)",
                isAPKHijack: true,
                apkPayloadSubpath: "assets"
            )
        }
        if lowerPaths.contains(where: {
            $0.contains("libsiglus") ||
            ($0.hasPrefix("assets/") && ($0.hasSuffix("scene.pck") || $0.hasSuffix("gameexe.dat")))
        }) {
            return EngineDetectionResult(
                engine: .siglus,
                confidence: 0.97,
                evidence: ["Tier 1 APK 劫持：检测到 SiglusEngine Scene.pck / Gameexe.dat 或 libsiglus.so"],
                variantHint: "APK 套壳劫持 (SiglusEngine wgpu Metal)",
                isAPKHijack: true,
                apkPayloadSubpath: "assets"
            )
        }
        if lowerPaths.contains(where: {
            $0.contains("libyuris") ||
            $0.contains("libyu_host") ||
            ($0.hasPrefix("assets/") && ($0.hasSuffix(".ypf") || $0.hasSuffix(".ybn")))
        }) {
            return EngineDetectionResult(
                engine: .yuris,
                confidence: 0.96,
                evidence: ["Tier 1 APK 劫持：检测到 YU-RIS .ypf / .ybn 或 libyuris.so"],
                variantHint: "APK 套壳劫持 (YU-RIS yuris-kernel)",
                isAPKHijack: true,
                apkPayloadSubpath: "assets"
            )
        }
        if lowerPaths.contains(where: {
            $0.contains("libopenbgi") ||
            ($0.hasPrefix("assets/") && ($0.hasSuffix("bgi.gdb") || $0.hasSuffix("ipl._bp")))
        }) {
            return EngineDetectionResult(
                engine: .bgiEthornell,
                confidence: 0.96,
                evidence: ["Tier 1 APK 劫持：检测到 BGI / Ethornell BGI.gdb / ipl._bp 或 libopenbgi.so"],
                variantHint: "APK 套壳劫持 (OpenBGI)",
                isAPKHijack: true,
                apkPayloadSubpath: "assets"
            )
        }
        if lowerPaths.contains(where: { $0.contains("libcatsystem2") }) ||
           (lowerPaths.contains(where: { $0.hasPrefix("assets/") && $0.hasSuffix(".int") }) &&
            lowerPaths.contains(where: { $0.hasPrefix("assets/") && ($0.hasSuffix(".cst") || $0.hasSuffix(".fes") || $0.hasSuffix("startup.xml")) })) {
            return EngineDetectionResult(
                engine: .catSystem2,
                confidence: 0.96,
                evidence: ["Tier 1 APK 劫持：检测到 CatSystem2 .int + .cst/.fes 或 libcatsystem2.so"],
                variantHint: "APK 套壳劫持 (CatSystem2)",
                isAPKHijack: true,
                apkPayloadSubpath: "assets"
            )
        }

        // Tier 3: True Android-Exclusive Apps/Games (Phase 8 GalDroidCore)
        if lowerPaths.contains(where: { $0.contains("libunity.so") || $0.contains("libil2cpp.so") }) {
            return EngineDetectionResult(
                engine: .androidUnity,
                confidence: 0.96,
                evidence: ["检测到 Unity (libunity.so / libil2cpp.so)，ABI: \(abiHint)"],
                variantHint: abiHint
            )
        }
        if lowerPaths.contains(where: { $0.contains("libgodot_android.so") }) {
            return EngineDetectionResult(
                engine: .androidGodot,
                confidence: 0.96,
                evidence: ["检测到 Godot Android (libgodot_android.so)，ABI: \(abiHint)"],
                variantHint: abiHint
            )
        }
        if fileSet.contains("androidmanifest.xml") || lowerPaths.contains(where: { $0.hasSuffix(".dex") }) {
            return EngineDetectionResult(
                engine: .androidNativeAPK,
                confidence: 0.90,
                evidence: ["检测到原生 AndroidManifest.xml / classes.dex，ABI: \(abiHint)"],
                variantHint: abiHint
            )
        }

        return EngineDetectionResult(engine: .unknown, confidence: 0.0, evidence: ["归档内未检测到已知 APK 或游戏特征"])
    }

    private static func detectWindowsPE(index: DirectoryIndex) -> EngineDetectionResult? {
        let exeFiles = index.allFilesLower.filter { $0.key.hasSuffix(".exe") }
        for (_, url) in exeFiles {
            if hasMagic(url: url, magic: [0x4D, 0x5A]) {
                return EngineDetectionResult(
                    engine: .windowsPE,
                    confidence: 0.85,
                    evidence: ["检测到未匹配已知开源引擎的 Windows PE 可执行程序 (\(url.lastPathComponent))"],
                    variantHint: "闭源 PC 独占 (Tier 2)"
                )
            }
        }
        return nil
    }

    private struct DirectoryIndex {
        let topNamesLower: [String: String]      // lowercase -> actual relative name
        let allFilesLower: [String: URL]         // lowercase relative path -> URL
        let allDirsLower: Set<String>            // lowercase relative dir paths
    }

    private static func scanDirectoryIndex(rootURL: URL) -> DirectoryIndex {
        let fm = FileManager.default
        var topNamesLower: [String: String] = [:]
        var allFilesLower: [String: URL] = [:]
        var allDirsLower: Set<String> = []

        if let topItems = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for item in topItems {
                topNamesLower[item.lastPathComponent.lowercased()] = item.lastPathComponent
            }
        }

        // Bounded recursive walk (max depth 3, max 4000 entries) to avoid slow traversal on massive asset trees
        func walk(dir: URL, relPrefix: String, depth: Int) {
            guard depth <= 3, allFilesLower.count < 4000 else { return }
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
                return
            }
            for item in items {
                let isSubDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let rel = relPrefix.isEmpty ? item.lastPathComponent : "\(relPrefix)/\(item.lastPathComponent)"
                let relLow = rel.lowercased()
                if isSubDir {
                    allDirsLower.insert(relLow)
                    walk(dir: item, relPrefix: rel, depth: depth + 1)
                } else {
                    allFilesLower[relLow] = item
                }
            }
        }
        walk(dir: rootURL, relPrefix: "", depth: 0)
        return DirectoryIndex(topNamesLower: topNamesLower, allFilesLower: allFilesLower, allDirsLower: allDirsLower)
    }

    private static func detectWebEngines(rootURL: URL, index: DirectoryIndex) -> EngineDetectionResult? {
        let prefixes = ["", "www/"]
        for prefix in prefixes {
            let htmlRel = "\(prefix)index.html"
            let htmRel = "\(prefix)index.htm"
            let entryRel: String?
            if index.allFilesLower[htmlRel] != nil {
                entryRel = resolveActualRelativePath(actualMap: index.allFilesLower, lowerPath: htmlRel)
            } else if index.allFilesLower[htmRel] != nil {
                entryRel = resolveActualRelativePath(actualMap: index.allFilesLower, lowerPath: htmRel)
            } else {
                entryRel = nil
            }
            guard let entry = entryRel, let htmlURL = index.allFilesLower[entry.lowercased()] else {
                continue
            }

            let prefixDir = prefix.isEmpty ? "" : String(prefix.dropLast())

            // RPG Maker MZ
            if index.allFilesLower["\(prefix)js/rmmz_core.js"] != nil {
                return EngineDetectionResult(
                    engine: .rpgMakerMZ,
                    confidence: 0.99,
                    evidence: ["检测到 \(entry) 与 \(prefix)js/rmmz_core.js"],
                    variantHint: prefix.isEmpty ? "Root Web" : "www/ 封装目录",
                    webEntryRelativePath: entry
                )
            }

            // RPG Maker MV
            if index.allFilesLower["\(prefix)js/rpg_core.js"] != nil {
                return EngineDetectionResult(
                    engine: .rpgMakerMV,
                    confidence: 0.99,
                    evidence: ["检测到 \(entry) 与 \(prefix)js/rpg_core.js"],
                    variantHint: prefix.isEmpty ? "Root Web" : "www/ 封装目录",
                    webEntryRelativePath: entry
                )
            }

            // TyranoScript / TyranoBuilder
            if index.allDirsLower.contains("\(prefix)tyrano") || index.allDirsLower.contains("\(prefix)data/scenario") {
                return EngineDetectionResult(
                    engine: .tyranoscript,
                    confidence: 0.98,
                    evidence: ["检测到 \(entry) 与 tyrano/ 或 data/scenario/"],
                    webEntryRelativePath: entry
                )
            }

            // Monogatari
            if index.allFilesLower["\(prefix)js/monogatari.js"] != nil ||
               index.allFilesLower["\(prefix)style/monogatari.css"] != nil ||
               index.allFilesLower["\(prefix)engine/core/monogatari.js"] != nil {
                return EngineDetectionResult(
                    engine: .monogatari,
                    confidence: 0.97,
                    evidence: ["检测到 \(entry) 与 Monogatari 核心脚本/样式"],
                    webEntryRelativePath: entry
                )
            }

            // Construct 2 / 3 HTML5
            if index.allFilesLower["\(prefix)c2runtime.js"] != nil ||
               index.allFilesLower["\(prefix)c3runtime.js"] != nil ||
               index.allFilesLower["\(prefix)scripts/c3runtime.js"] != nil {
                return EngineDetectionResult(
                    engine: .constructHTML5,
                    confidence: 0.96,
                    evidence: ["检测到 \(entry) 与 Construct runtime 脚本"],
                    webEntryRelativePath: entry
                )
            }

            // WebGAL
            if (index.allFilesLower["\(prefix)game/config.txt"] != nil &&
                (index.allDirsLower.contains("\(prefix)game/scene") || index.allDirsLower.contains("\(prefix)assets"))) {
                return EngineDetectionResult(
                    engine: .webgal,
                    confidence: 0.96,
                    evidence: ["检测到 \(entry) 与 WebGAL game/config.txt"],
                    webEntryRelativePath: entry
                )
            }

            // Inspect index.html content for WebGAL / Tyrano / Twine / Monogatari / Light.vn markers
            if let htmlSnippet = readTextPrefix(url: htmlURL, maxBytes: 16384)?.lowercased() {
                if htmlSnippet.contains("webgal") || htmlSnippet.contains("openwebgal") {
                    return EngineDetectionResult(
                        engine: .webgal,
                        confidence: 0.94,
                        evidence: ["\(entry) 包含 WebGAL 引导标记"],
                        webEntryRelativePath: entry
                    )
                }
                if htmlSnippet.contains("tyrano") {
                    return EngineDetectionResult(
                        engine: .tyranoscript,
                        confidence: 0.93,
                        evidence: ["\(entry) 引用 TyranoScript 运行时"],
                        webEntryRelativePath: entry
                    )
                }
                if htmlSnippet.contains("<tw-storydata") || htmlSnippet.contains("sugarcube") || htmlSnippet.contains("harlowe") {
                    return EngineDetectionResult(
                        engine: .twine,
                        confidence: 0.95,
                        evidence: ["\(entry) 包含 Twine StoryData 特征"],
                        webEntryRelativePath: entry
                    )
                }
                if htmlSnippet.contains("monogatari") {
                    return EngineDetectionResult(
                        engine: .monogatari,
                        confidence: 0.92,
                        evidence: ["\(entry) 引用 Monogatari 框架"],
                        webEntryRelativePath: entry
                    )
                }
                if htmlSnippet.contains("light.vn") || htmlSnippet.contains("lightvn") {
                    return EngineDetectionResult(
                        engine: .lightVNWeb,
                        confidence: 0.90,
                        evidence: ["\(entry) 包含 Light.vn Web 标识"],
                        webEntryRelativePath: entry
                    )
                }
            }

            // Check Light.vn Web folder cues
            if !prefixDir.isEmpty || index.allDirsLower.contains("\(prefix)scripts") {
                if index.allFilesLower.keys.contains(where: { $0.hasPrefix(prefix) && $0.contains("lightvn") }) {
                    return EngineDetectionResult(
                        engine: .lightVNWeb,
                        confidence: 0.88,
                        evidence: ["检测到 Light.vn Web 目录特征"],
                        webEntryRelativePath: entry
                    )
                }
            }
        }
        return nil
    }

    private static func detectNativeEngines(rootURL: URL, index: DirectoryIndex) -> EngineDetectionResult? {
        // KiriKiri2 / KiriKiriZ
        let xp3Files = index.allFilesLower.filter { $0.key.hasSuffix(".xp3") }
        let hasStartupTJS = index.allFilesLower["startup.tjs"] != nil || index.allFilesLower["data/startup.tjs"] != nil
        let hasKS = index.allFilesLower.keys.contains { $0.hasSuffix(".ks") }
        if !xp3Files.isEmpty || hasStartupTJS {
            var ev: [String] = []
            if let firstXP3 = xp3Files.values.first {
                if hasMagic(url: firstXP3, magic: xp3Magic) {
                    ev.append("XP3 文件头魔数校验通过 (\(firstXP3.lastPathComponent))")
                } else {
                    ev.append("检测到 .xp3 封包 (\(firstXP3.lastPathComponent))")
                }
            }
            if hasStartupTJS { ev.append("检测到 startup.tjs") }
            if hasKS { ev.append("检测到 .ks 剧本文件") }
            let isZ = index.allFilesLower.keys.contains { $0.contains("krkrz") } ||
                      index.allDirsLower.contains("plugin64")
            return EngineDetectionResult(
                engine: isZ ? .kirikiriZ : .kirikiri2,
                confidence: 0.97,
                evidence: ev,
                variantHint: isZ ? "KiriKiriZ" : "KiriKiri2"
            )
        }

        // Ren'Py
        let rpaFiles = index.allFilesLower.filter { $0.key.hasSuffix(".rpa") }
        let hasRenpyDir = index.allDirsLower.contains("renpy")
        let hasRpyc = index.allFilesLower.keys.contains { $0.hasPrefix("game/") && $0.hasSuffix(".rpyc") }
        if hasRenpyDir || !rpaFiles.isEmpty || hasRpyc {
            var ev: [String] = []
            var hint = "Ren'Py 8 / 通用"
            if hasRenpyDir { ev.append("检测到 renpy/ 运行时目录") }
            if let rpa = rpaFiles.values.first {
                if let prefix = readTextPrefix(url: rpa, maxBytes: 16), prefix.hasPrefix("RPA-") {
                    let ver = prefix.components(separatedBy: " ").first ?? "RPA"
                    ev.append("RPA 魔数匹配 (\(ver))")
                } else {
                    ev.append("检测到 .rpa 归档 (\(rpa.lastPathComponent))")
                }
            }
            if hasRpyc { ev.append("检测到 game/*.rpyc 编译脚本") }
            if index.allFilesLower.keys.contains(where: { $0.hasPrefix("lib/py2") }) {
                hint = "Ren'Py 6/7 (Python 2 遗留版)"
            } else if index.allFilesLower.keys.contains(where: { $0.hasPrefix("lib/py3") }) {
                hint = "Ren'Py 8 (Python 3)"
            }
            return EngineDetectionResult(engine: .renpy, confidence: 0.97, evidence: ev, variantHint: hint)
        }

        // Ponscripter / ONScripter / NScripter
        if index.allFilesLower["pns.cfg"] != nil || index.allFilesLower.keys.contains(where: { $0.hasSuffix(".pns") }) {
            return EngineDetectionResult(
                engine: .ponscripter,
                confidence: 0.96,
                evidence: ["检测到 Ponscripter 配置文件 pns.cfg"],
                variantHint: "Ponscripter"
            )
        }
        let hasNScript = index.allFilesLower["nscript.dat"] != nil ||
                         index.allFilesLower["0.txt"] != nil ||
                         index.allFilesLower["00.txt"] != nil ||
                         index.allFilesLower["nscr_sec.dat"] != nil
        let hasNSArchive = index.allFilesLower["arc.nsa"] != nil ||
                           index.allFilesLower["arc.sar"] != nil ||
                           index.allFilesLower.keys.contains(where: { $0.hasSuffix(".nsa") })
        if hasNScript || hasNSArchive {
            var ev: [String] = []
            if hasNScript { ev.append("检测到 NScripter 剧本 (nscript.dat / 0.txt / 00.txt)") }
            if hasNSArchive { ev.append("检测到 NSA/SAR 封包") }
            let hasNSLua = index.allFilesLower["system.lua"] != nil || index.allFilesLower.keys.contains(where: { $0.hasSuffix(".lua") })
            if hasNSLua { ev.append("检测到 NSLua (system.lua)") }
            return EngineDetectionResult(
                engine: .onscripter,
                confidence: 0.95,
                evidence: ev,
                variantHint: hasNSLua ? "ONScripter (含 NSLua)" : "ONScripter / NScripter"
            )
        }

        // VNDS
        if index.allFilesLower["info.txt"] != nil && index.allFilesLower["script/main.scr"] != nil {
            return EngineDetectionResult(
                engine: .vnds,
                confidence: 0.98,
                evidence: ["检测到 info.txt 与 script/main.scr"]
            )
        }

        // RPG Maker 2000 / 2003
        if index.allFilesLower["rpg_rt.ldb"] != nil || index.allFilesLower["rpg_rt.lmt"] != nil {
            return EngineDetectionResult(
                engine: .rpgMaker2k2k3,
                confidence: 0.99,
                evidence: ["检测到 RPG_RT.ldb / RPG_RT.lmt"]
            )
        }

        // RPG Maker XP / VX / VX Ace
        let rgssFiles = index.allFilesLower.filter {
            $0.key == "game.rgssad" || $0.key == "game.rgss2a" || $0.key == "game.rgss3a" ||
            $0.key.hasSuffix(".rgssad") || $0.key.hasSuffix(".rgss2a") || $0.key.hasSuffix(".rgss3a")
        }
        let hasRGSSScripts = index.allFilesLower["data/scripts.rxdata"] != nil ||
                             index.allFilesLower["data/scripts.rvdata"] != nil ||
                             index.allFilesLower["data/scripts.rvdata2"] != nil
        if !rgssFiles.isEmpty || hasRGSSScripts {
            var ev: [String] = []
            if let first = rgssFiles.values.first {
                if let prefix = readTextPrefix(url: first, maxBytes: 8), prefix.hasPrefix("RGSSAD") {
                    ev.append("RGSSAD 封包魔数匹配 (\(first.lastPathComponent))")
                } else {
                    ev.append("检测到 RGSS 归档 (\(first.lastPathComponent))")
                }
            }
            if hasRGSSScripts { ev.append("检测到 Data/Scripts.rxdata/rvdata*") }
            return EngineDetectionResult(engine: .rpgMakerXPVXVXA, confidence: 0.97, evidence: ev)
        }

        // SiglusEngine (check before RealLive because both may use *.g00, Siglus has Scene.pck / Gameexe.dat)
        if index.allFilesLower["scene.pck"] != nil ||
           (index.allFilesLower["gameexe.dat"] != nil && index.allFilesLower.keys.contains(where: { $0.hasSuffix(".g00") || $0.hasSuffix(".omv") })) {
            return EngineDetectionResult(
                engine: .siglus,
                confidence: 0.96,
                evidence: ["检测到 Scene.pck / Gameexe.dat 特征"]
            )
        }

        // RealLive / AVG32
        if index.allFilesLower["gameexe.ini"] != nil &&
           (index.allFilesLower["seen.txt"] != nil || index.allDirsLower.contains("g00") || index.allDirsLower.contains("pdt")) {
            let isAVG32 = index.allDirsLower.contains("pdt") && !index.allDirsLower.contains("g00")
            return EngineDetectionResult(
                engine: isAVG32 ? .avg32 : .realLive,
                confidence: 0.94,
                evidence: ["检测到 Gameexe.ini 与 \(isAVG32 ? "PDT/" : "Seen.txt / G00/")"]
            )
        }

        // AliceSoft System 3.x / 4.x
        let afaFiles = index.allFilesLower.filter { $0.key.hasSuffix(".afa") }
        let ainFiles = index.allFilesLower.filter { $0.key.hasSuffix(".ain") }
        let aldFiles = index.allFilesLower.filter { $0.key.hasSuffix(".ald") }
        if index.allFilesLower["system40.ini"] != nil || !afaFiles.isEmpty || !ainFiles.isEmpty {
            var ev: [String] = []
            if let afa = afaFiles.values.first,
               let magic = readTextPrefix(url: afa, maxBytes: 8),
               magic.hasPrefix("AFAH") {
                ev.append("AFAH 封包魔数匹配 (\(afa.lastPathComponent))")
            }
            if !ainFiles.isEmpty { ev.append("检测到 System 4 .ain 字节码") }
            if index.allFilesLower["system40.ini"] != nil { ev.append("检测到 System40.ini") }
            return EngineDetectionResult(engine: .aliceSoftSys4, confidence: 0.96, evidence: ev)
        }
        if !aldFiles.isEmpty {
            return EngineDetectionResult(
                engine: .aliceSoftSys3,
                confidence: 0.92,
                evidence: ["检测到 AliceSoft .ald 封包"]
            )
        }

        // Artemis Engine (*.pfs / root.pfs)
        let pfsFiles = index.allFilesLower.filter { $0.key.hasSuffix(".pfs") }
        if let firstPfs = index.allFilesLower["root.pfs"] ?? pfsFiles.values.first {
            var ev = ["检测到 Artemis 封包 (\(firstPfs.lastPathComponent))"]
            if let magic = readTextPrefix(url: firstPfs, maxBytes: 4),
               magic.hasPrefix("pf8") || magic.hasPrefix("pf6") || magic.hasPrefix("pf2") {
                ev.append("PFS 魔数匹配 (\(String(magic.prefix(3))))")
            }
            return EngineDetectionResult(engine: .artemis, confidence: 0.96, evidence: ev)
        }

        // CatSystem2 (*.int / *.cst / *.hg3 / *.fes)
        let intFiles = index.allFilesLower.filter { $0.key.hasSuffix(".int") }
        if let firstInt = intFiles.values.first {
            if let magic = readTextPrefix(url: firstInt, maxBytes: 4), magic.hasPrefix("KIF") {
                return EngineDetectionResult(
                    engine: .catSystem2,
                    confidence: 0.97,
                    evidence: ["KIF 魔数匹配 (\(firstInt.lastPathComponent))"]
                )
            }
        }
        if index.allFilesLower.keys.contains(where: { $0.hasSuffix(".cst") || $0.hasSuffix(".hg3") || $0.hasSuffix(".fes") }) {
            return EngineDetectionResult(
                engine: .catSystem2,
                confidence: 0.93,
                evidence: ["检测到 CatSystem2 .cst / .hg3 / .fes 资源文件"]
            )
        }

        // BGI / Ethornell
        let arcFiles = index.allFilesLower.filter { $0.key.hasSuffix(".arc") }
        if index.allFilesLower["bgi.gdb"] != nil ||
           index.allFilesLower["ipl._bp"] != nil ||
           arcFiles.values.contains(where: {
               guard let magic = readTextPrefix(url: $0, maxBytes: 16) else { return false }
               return magic.hasPrefix("PackFile") || magic.hasPrefix("BURIKO ARC20")
           }) {
            return EngineDetectionResult(
                engine: .bgiEthornell,
                confidence: 0.97,
                evidence: ["检测到 BGI.gdb / ipl._bp 或 BURIKO ARC20 / PackFile 封包魔数"]
            )
        }

        // YU-RIS (*.ypf / yst*.ybn)
        let ypfFiles = index.allFilesLower.filter { $0.key.hasSuffix(".ypf") }
        if let firstYpf = ypfFiles.values.first {
            var ev = ["检测到 YU-RIS .ypf 封包 (\(firstYpf.lastPathComponent))"]
            if let magic = readTextPrefix(url: firstYpf, maxBytes: 4), magic.hasPrefix("YPF") {
                ev.append("YPF 魔数校验通过")
            }
            return EngineDetectionResult(engine: .yuris, confidence: 0.96, evidence: ev)
        }
        if index.allFilesLower.keys.contains(where: { $0.hasSuffix(".ybn") }) {
            return EngineDetectionResult(
                engine: .yuris,
                confidence: 0.90,
                evidence: ["检测到 .ybn 脚本字节码"]
            )
        }

        // Check rootURL fallback unused warning avoidance
        _ = rootURL
        return nil
    }

    private static func detectAndroidDirectory(index: DirectoryIndex) -> EngineDetectionResult? {
        if let baseAPK = index.allFilesLower["base.apk"] ?? index.allFilesLower.first(where: { $0.key.hasSuffix(".apk") })?.value {
            return detectAPK(at: baseAPK)
        }
        let entries = Array(index.allFilesLower.keys)
        if index.allFilesLower["androidmanifest.xml"] != nil ||
           entries.contains(where: { $0.hasSuffix(".dex") }) ||
           entries.contains(where: { $0.hasPrefix("lib/arm64-v8a/") || $0.hasPrefix("lib/armeabi-v7a/") }) {
            return detectArchiveEntries(entries)
        }
        return nil
    }

    private static func resolveActualRelativePath(actualMap: [String: URL], lowerPath: String) -> String {
        guard let url = actualMap[lowerPath] else { return lowerPath }
        // Reconstruct relative path from components relative to actual suffixes
        let comps = lowerPath.split(separator: "/").map(String.init)
        if comps.count == 1 {
            return url.lastPathComponent
        }
        let parent = url.deletingLastPathComponent().lastPathComponent
        return "\(parent)/\(url.lastPathComponent)"
    }

    private static func readTextPrefix(url: URL, maxBytes: Int) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        guard let data = try? fh.read(upToCount: maxBytes) else { return nil }
        return String(data: data, encoding: .isoLatin1)
    }

    private static func hasMagic(url: URL, magic: [UInt8]) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        guard let data = try? fh.read(upToCount: magic.count), data.count >= magic.count else { return false }
        return Array(data.prefix(magic.count)) == magic
    }
}
