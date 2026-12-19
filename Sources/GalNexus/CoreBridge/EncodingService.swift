import CoreFoundation
import Foundation
import GalCoreABI

public enum TextEncodingOption: String, CaseIterable, Codable, Identifiable {
    case auto = "AUTO"
    case utf8 = "UTF-8"
    case shiftJIS = "SHIFT-JIS"
    case gb18030 = "GB18030"
    case big5 = "BIG5"
    case eucJP = "EUC-JP"
    case utf16LE = "UTF-16LE"
    case utf16BE = "UTF-16BE"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动检测 (uchardet + 日/中启发式)"
        case .utf8: return "UTF-8"
        case .shiftJIS: return "Shift-JIS / CP932 (日文)"
        case .gb18030: return "GB18030 / GBK (简体中文)"
        case .big5: return "Big5-HKSCS (繁体中文)"
        case .eucJP: return "EUC-JP (日文)"
        case .utf16LE: return "UTF-16 LE"
        case .utf16BE: return "UTF-16 BE"
        }
    }

    public var stringEncoding: String.Encoding {
        switch self {
        case .auto, .utf8:
            return .utf8
        case .shiftJIS:
            let cf = CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        case .gb18030:
            let cf = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        case .big5:
            let cf = CFStringEncoding(CFStringEncodings.big5_HKSCS_1999.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        case .eucJP:
            return .japaneseEUC
        case .utf16LE:
            return .utf16LittleEndian
        case .utf16BE:
            return .utf16BigEndian
        }
    }
}

public struct InstalledFontFile: Identifiable, Hashable {
    public var id: String { fileName }
    public let fileName: String
    public let familyHint: String
    public let fileURL: URL
    public let fileSizeBytes: Int64
}

@MainActor
public final class EncodingService: ObservableObject {
    @Published public private(set) var installedFonts: [InstalledFontFile] = []
    @Published public private(set) var hasBundledFallbackFont: Bool = false
    @Published public var windowsFontMappings: [String: String] {
        didSet { saveMappings() }
    }

    public static let bundledFallbackFontFileName = "GalNexusFallbackCJK.ttf"
    public static let defaultCoreFontFileName = "default.ttf"

    public let fontsDirectory: URL
    private let mappingsFileURL: URL

    public static let defaultWindowsFontAliases: [String] = [
        "MS Gothic",
        "MS PGothic",
        "MS Mincho",
        "MS PMincho",
        "Meiryo",
        "Yu Gothic",
        "SimHei",
        "SimSun",
        "NSimSun",
        "Microsoft YaHei"
    ]

    public init(baseDirectory: URL? = nil) {
        let appSupport = baseDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let root = appSupport.appendingPathComponent("GalNexus", isDirectory: true)
        self.fontsDirectory = root.appendingPathComponent("Fonts", isDirectory: true)
        self.mappingsFileURL = root.appendingPathComponent("font_mappings.json")
        self.windowsFontMappings = [:]

        try? FileManager.default.createDirectory(at: fontsDirectory, withIntermediateDirectories: true)
        seedDefaultFallbackFontIfNeeded()
        loadMappings()
        reloadInstalledFonts()
    }

    nonisolated public static func bundledFallbackFontURL() -> URL? {
        let candidates: [Bundle] = [Bundle.main, Bundle(for: EncodingService.self)] + Bundle.allBundles
        for bundle in candidates {
            if let url = bundle.url(forResource: "GalNexusFallbackCJK", withExtension: "ttf") {
                return url
            }
        }
        return nil
    }

    public func resolvedFallbackFontPath() -> String? {
        let seeded = fontsDirectory.appendingPathComponent(Self.defaultCoreFontFileName)
        if FileManager.default.fileExists(atPath: seeded.path) {
            return seeded.path
        }
        return Self.bundledFallbackFontURL()?.path
    }

    private func seedDefaultFallbackFontIfNeeded() {
        let fm = FileManager.default
        let destURL = fontsDirectory.appendingPathComponent(Self.defaultCoreFontFileName)
        let bundled = Self.bundledFallbackFontURL()
        let destAttrs = try? fm.attributesOfItem(atPath: destURL.path)
        let destSize = (destAttrs?[.size] as? NSNumber)?.int64Value ?? 0
        if destSize > 0 {
            hasBundledFallbackFont = true
            return
        }
        guard let bundled else {
            hasBundledFallbackFont = false
            return
        }
        try? fm.removeItem(at: destURL)
        do {
            try fm.copyItem(at: bundled, to: destURL)
            hasBundledFallbackFont = true
        } catch {
            hasBundledFallbackFont = fm.fileExists(atPath: bundled.path)
        }
    }

    nonisolated public static func detectEncoding(of data: Data) -> (option: TextEncodingOption, confidence: Float, rawName: String) {
        if data.isEmpty {
            return (.utf8, 1.0, "UTF-8")
        }
        var res = gal_encoding_result_t()
        data.withUnsafeBytes { rawBuf in
            if let ptr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                gal_encoding_detect(ptr, rawBuf.count, &res)
            }
        }
        let rawName = withUnsafePointer(to: res.raw_charset) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: res.raw_charset)) {
                String(cString: $0)
            }
        }
        let mapped: TextEncodingOption
        switch res.encoding {
        case GAL_ENC_SHIFT_JIS: mapped = .shiftJIS
        case GAL_ENC_GB18030: mapped = .gb18030
        case GAL_ENC_BIG5: mapped = .big5
        case GAL_ENC_EUC_JP: mapped = .eucJP
        case GAL_ENC_UTF16_LE: mapped = .utf16LE
        case GAL_ENC_UTF16_BE: mapped = .utf16BE
        case GAL_ENC_UTF8, GAL_ENC_ASCII: mapped = .utf8
        default: mapped = .shiftJIS
        }
        return (mapped, res.confidence, rawName)
    }

    nonisolated public static func decodeBytes(_ data: Data, preferredEncoding: TextEncodingOption = .auto) -> String? {
        if preferredEncoding != .auto {
            return String(data: data, encoding: preferredEncoding.stringEncoding)
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        let detected = detectEncoding(of: data)
        if let decoded = String(data: data, encoding: detected.option.stringEncoding) {
            return decoded
        }
        for candidate in [TextEncodingOption.shiftJIS, .gb18030, .big5, .eucJP] {
            if let decoded = String(data: data, encoding: candidate.stringEncoding) {
                return decoded
            }
        }
        return nil
    }

    public func reloadInstalledFonts() {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: fontsDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            installedFonts = []
            return
        }
        let allowed = Set(["ttf", "otf", "ttc"])
        installedFonts = urls
            .filter {
                allowed.contains($0.pathExtension.lowercased()) &&
                $0.lastPathComponent != Self.defaultCoreFontFileName
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { url in
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                let stem = url.deletingPathExtension().lastPathComponent
                return InstalledFontFile(fileName: url.lastPathComponent, familyHint: stem, fileURL: url, fileSizeBytes: size)
            }
    }

    public func importFont(from sourceURL: URL) throws -> InstalledFontFile {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { sourceURL.stopAccessingSecurityScopedResource() }
        }
        try FileManager.default.createDirectory(at: fontsDirectory, withIntermediateDirectories: true)
        let destURL = fontsDirectory.appendingPathComponent(sourceURL.lastPathComponent)
        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destURL)
        reloadInstalledFonts()
        guard let item = installedFonts.first(where: { $0.fileName == sourceURL.lastPathComponent }) else {
            throw NSError(domain: "GalNexus.EncodingService", code: -1, userInfo: [NSLocalizedDescriptionKey: "字体文件导入失败"])
        }
        return item
    }

    public func removeFont(_ font: InstalledFontFile) throws {
        if FileManager.default.fileExists(atPath: font.fileURL.path) {
            try FileManager.default.removeItem(at: font.fileURL)
        }
        for (alias, mapped) in windowsFontMappings where mapped == font.fileName {
            windowsFontMappings.removeValue(forKey: alias)
        }
        reloadInstalledFonts()
    }

    public func setMapping(windowsFontName: String, targetFontFileName: String?) {
        let key = windowsFontName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if let target = targetFontFileName, !target.isEmpty {
            windowsFontMappings[key] = target
        } else {
            windowsFontMappings.removeValue(forKey: key)
        }
    }

    private func loadMappings() {
        guard let data = try? Data(contentsOf: mappingsFileURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return
        }
        windowsFontMappings = decoded
    }

    private func saveMappings() {
        guard let data = try? JSONEncoder().encode(windowsFontMappings) else { return }
        try? data.write(to: mappingsFileURL, options: .atomic)
    }
}
