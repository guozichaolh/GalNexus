import Foundation
import GalCoreABI

private final class ArchiveBridgeContext: @unchecked Sendable {
    let preferredEncoding: TextEncodingOption
    let progressHandler: @Sendable (UInt64, UInt64, String) -> Void
    private let lock = NSLock()
    private var cancelled = false

    init(preferredEncoding: TextEncodingOption, progressHandler: @escaping @Sendable (UInt64, UInt64, String) -> Void) {
        self.preferredEncoding = preferredEncoding
        self.progressHandler = progressHandler
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

private func galSwiftDecodeArchiveName(
    rawBytes: UnsafePointer<UInt8>?,
    rawLen: Int,
    outUTF8: UnsafeMutablePointer<CChar>?,
    outCap: Int,
    userdata: UnsafeMutableRawPointer?
) -> Bool {
    guard let rawBytes, rawLen > 0, let outUTF8, outCap > 1 else { return false }
    let preferred: TextEncodingOption
    if let userdata {
        let ctx = Unmanaged<ArchiveBridgeContext>.fromOpaque(userdata).takeUnretainedValue()
        preferred = ctx.preferredEncoding
    } else {
        preferred = .auto
    }
    let data = Data(bytes: rawBytes, count: rawLen)
    guard let decoded = EncodingService.decodeBytes(data, preferredEncoding: preferred) else {
        return false
    }
    let utf8 = Array(decoded.utf8)
    guard utf8.count + 1 <= outCap else { return false }
    for (idx, byte) in utf8.enumerated() {
        outUTF8[idx] = CChar(bitPattern: byte)
    }
    outUTF8[utf8.count] = 0
    return true
}

private func galSwiftArchiveProgress(
    entriesDone: UInt64,
    bytesWritten: UInt64,
    currentEntryUTF8: UnsafePointer<CChar>?,
    userdata: UnsafeMutableRawPointer?
) -> Bool {
    guard let userdata else { return true }
    let ctx = Unmanaged<ArchiveBridgeContext>.fromOpaque(userdata).takeUnretainedValue()
    if ctx.isCancelled {
        return false
    }
    let name = currentEntryUTF8.map { String(cString: $0) } ?? ""
    ctx.progressHandler(entriesDone, bytesWritten, name)
    return !ctx.isCancelled
}

@MainActor
public final class ArchiveImportService: ObservableObject {
    @Published public private(set) var isExtracting: Bool = false
    @Published public private(set) var entriesExtracted: UInt64 = 0
    @Published public private(set) var bytesWritten: UInt64 = 0
    @Published public private(set) var currentEntryName: String = ""
    @Published public private(set) var lastError: String?

    private var activeContext: ArchiveBridgeContext?

    public init() {}

    public func cancelCurrentExtraction() {
        activeContext?.cancel()
    }

    public func importArchive(
        from archiveURL: URL,
        library: GameLibraryStore,
        preferredEncoding: TextEncodingOption = .auto
    ) async throws -> GameEntry {
        guard !isExtracting else {
            throw NSError(domain: "GalNexus.Archive", code: -1, userInfo: [NSLocalizedDescriptionKey: "已有正在进行中的解压任务"])
        }

        isExtracting = true
        entriesExtracted = 0
        bytesWritten = 0
        currentEntryName = archiveURL.lastPathComponent
        lastError = nil

        let gameID = UUID()
        let stageFolderName = "stage-\(gameID.uuidString)"
        let stageURL = library.gamesSandboxDirectory.appendingPathComponent(stageFolderName, isDirectory: true)
        let finalFolderName = gameID.uuidString
        let finalURL = library.gamesSandboxDirectory.appendingPathComponent(finalFolderName, isDirectory: true)

        let ctx = ArchiveBridgeContext(preferredEncoding: preferredEncoding) { [weak self] entries, bytes, name in
            Task { @MainActor in
                guard let self else { return }
                self.entriesExtracted = entries
                self.bytesWritten = bytes
                self.currentEntryName = name
            }
        }
        activeContext = ctx

        defer {
            isExtracting = false
            activeContext = nil
        }

        let archiveExt = archiveURL.pathExtension.lowercased()
        let isAPKLike = (archiveExt == "apk" || archiveExt == "xapk")
        let preAPKDetection: EngineDetectionResult? = isAPKLike ? EngineDetector.detectAPK(at: archiveURL) : nil

        do {
            try await Task.detached(priority: .userInitiated) {
                let accessed = archiveURL.startAccessingSecurityScopedResource()
                defer {
                    if accessed { archiveURL.stopAccessingSecurityScopedResource() }
                }

                let fm = FileManager.default
                // Tier 3 True-Android APK: preserve base.apk untouched for Clean mmap without 2x disk unpack
                if let apk = preAPKDetection,
                   !apk.isAPKHijack,
                   apk.engine.camp == .tier3Android,
                   archiveExt == "apk" {
                    try fm.createDirectory(at: finalURL, withIntermediateDirectories: true)
                    let destAPK = finalURL.appendingPathComponent("base.apk")
                    try fm.copyItem(at: archiveURL, to: destAPK)
                    try? fm.removeItem(at: stageURL)
                    return
                }

                try fm.createDirectory(at: stageURL, withIntermediateDirectories: true)

                var errBuf = [CChar](repeating: 0, count: 512)
                let opaque = Unmanaged.passUnretained(ctx).toOpaque()
                let rc = archiveURL.path.withCString { srcPtr in
                    stageURL.path.withCString { dstPtr in
                        errBuf.withUnsafeMutableBufferPointer { errPtr in
                            gal_archive_extract_stream(
                                srcPtr,
                                dstPtr,
                                galSwiftDecodeArchiveName,
                                galSwiftArchiveProgress,
                                opaque,
                                errPtr.baseAddress,
                                errPtr.count
                            )
                        }
                    }
                }

                if rc != GAL_OK {
                    try? fm.removeItem(at: stageURL)
                    let msg = String(cString: errBuf)
                    let desc = rc == GAL_ERR_CANCELLED ? "已取消解压" : (msg.isEmpty ? "归档解压失败 (\(rc.rawValue))" : msg)
                    throw NSError(domain: "GalNexus.Archive", code: Int(rc.rawValue), userInfo: [NSLocalizedDescriptionKey: desc])
                }

                // Tier 1 APK Smart Hijack: strip outer APK shell and hoist inner engine assets directly
                if let apk = preAPKDetection, apk.isAPKHijack, let sub = apk.apkPayloadSubpath, !sub.isEmpty {
                    let payloadURL = stageURL.appendingPathComponent(sub, isDirectory: true)
                    if fm.fileExists(atPath: payloadURL.path) {
                        try fm.moveItem(at: payloadURL, to: finalURL)
                        try? fm.removeItem(at: stageURL)
                        if apk.engine == .renpy {
                            Self.normalizeRenPyRaptDirectoryIfNeeded(at: finalURL, fm: fm)
                        }
                        return
                    }
                }

                // Automatically unwrap up to 3 levels of single nested container folders (excluding __MACOSX)
                let unwrappedSource = Self.unwrapSingleNestedDirectory(from: stageURL, maxDepth: 3, fm: fm)
                try fm.moveItem(at: unwrappedSource, to: finalURL)
                if unwrappedSource != stageURL {
                    try? fm.removeItem(at: stageURL)
                }
                Self.normalizeRenPyRaptDirectoryIfNeeded(at: finalURL, fm: fm)
            }.value

            var detection = EngineDetector.detect(at: finalURL)
            if let apk = preAPKDetection, detection.engine == .unknown || (apk.isAPKHijack && apk.engine.camp != .campA) {
                detection = apk
            }
            let baseTitle = archiveURL.deletingPathExtension().lastPathComponent
            return library.registerSandboxGame(
                title: baseTitle.isEmpty ? "Imported Game" : baseTitle,
                folderName: finalFolderName,
                detection: detection
            )
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }

    nonisolated public static func unwrapSingleNestedDirectory(from rootURL: URL, maxDepth: Int = 3, fm: FileManager = .default) -> URL {
        let stopFolderNames: Set<String> = ["www", "game", "data", "tyrano", "renpy", "script", "assets", "js"]
        var current = rootURL
        for _ in 0..<max(0, maxDepth) {
            guard let items = try? fm.contentsOfDirectory(
                at: current,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                break
            }
            let filtered = items.filter { $0.lastPathComponent != "__MACOSX" }
            guard filtered.count == 1, let only = filtered.first else {
                break
            }
            let isDir = (try? only.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { break }
            if stopFolderNames.contains(only.lastPathComponent.lowercased()) {
                break
            }
            current = only
        }
        return current
    }

    nonisolated private static func normalizeRenPyRaptDirectoryIfNeeded(at rootURL: URL, fm: FileManager) {
        let gameURL = rootURL.appendingPathComponent("game", isDirectory: true)
        let xGameURL = rootURL.appendingPathComponent("x-game", isDirectory: true)
        guard !fm.fileExists(atPath: gameURL.path), fm.fileExists(atPath: xGameURL.path) else {
            return
        }

        func stripXPrefix(_ name: String) -> String {
            name.hasPrefix("x-") ? String(name.dropFirst(2)) : name
        }

        func moveStrippingPrefix(from srcDir: URL, to dstDir: URL) {
            try? fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
            guard let items = try? fm.contentsOfDirectory(
                at: srcDir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                return
            }
            for item in items {
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let cleanName = stripXPrefix(item.lastPathComponent)
                let dest = dstDir.appendingPathComponent(cleanName, isDirectory: isDir)
                if isDir {
                    moveStrippingPrefix(from: item, to: dest)
                } else {
                    try? fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
                    if !fm.fileExists(atPath: dest.path) {
                        try? fm.moveItem(at: item, to: dest)
                    }
                }
            }
        }

        moveStrippingPrefix(from: xGameURL, to: gameURL)
        try? fm.removeItem(at: xGameURL)
    }
}
