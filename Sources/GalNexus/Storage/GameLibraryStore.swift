import Foundation

public struct ResolvedGameLocation {
    public let rootURL: URL
    public let isSecurityScoped: Bool
    public let refreshedBookmarkData: Data?

    public func stopAccessIfNeeded() {
        if isSecurityScoped {
            rootURL.stopAccessingSecurityScopedResource()
        }
    }
}

public enum GameLibraryError: LocalizedError {
    case bookmarkCreationFailed(String)
    case missingStorageLocation
    case bookmarkResolutionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .bookmarkCreationFailed(let msg): return "无法创建安全作用域书签: \(msg)"
        case .missingStorageLocation: return "游戏路径或书签已丢失"
        case .bookmarkResolutionFailed(let msg): return "无法访问外部目录（可能已被移动或权限失效）: \(msg)"
        }
    }
}

@MainActor
public final class GameLibraryStore: ObservableObject {
    @Published public private(set) var games: [GameEntry] = []

    public let rootDirectory: URL
    public let gamesSandboxDirectory: URL
    public let savesDirectory: URL
    private let libraryFileURL: URL

    public init(baseDirectory: URL? = nil) {
        let appSupport = baseDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.rootDirectory = appSupport.appendingPathComponent("GalNexus", isDirectory: true)
        self.gamesSandboxDirectory = rootDirectory.appendingPathComponent("Games", isDirectory: true)
        self.savesDirectory = rootDirectory.appendingPathComponent("Saves", isDirectory: true)
        self.libraryFileURL = rootDirectory.appendingPathComponent("library.json")

        try? FileManager.default.createDirectory(at: gamesSandboxDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: savesDirectory, withIntermediateDirectories: true)
        load()
    }

    public func saveDirectory(for gameID: UUID) -> URL {
        let dir = savesDirectory.appendingPathComponent(gameID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    public func importSecurityScopedURL(_ url: URL) throws -> GameEntry {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        // iOS bookmarkData MUST NOT use macOS-only .withSecurityScope
        let bookmark: Data
        do {
            bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            throw GameLibraryError.bookmarkCreationFailed(error.localizedDescription)
        }

        let detection = EngineDetector.detect(at: url)
        let title = url.deletingPathExtension().lastPathComponent
        let entry = GameEntry(
            title: title.isEmpty ? url.lastPathComponent : title,
            detectedEngine: detection.engine,
            detectionConfidence: detection.confidence,
            detectionEvidence: detection.evidence,
            variantHint: detection.variantHint,
            webEntryRelativePath: detection.webEntryRelativePath,
            storageMode: .securityScopedBookmark,
            bookmarkData: bookmark
        )
        upsert(entry)
        return entry
    }

    @discardableResult
    public func registerSandboxGame(title: String, folderName: String, detection: EngineDetectionResult) -> GameEntry {
        let entry = GameEntry(
            title: title,
            detectedEngine: detection.engine,
            detectionConfidence: detection.confidence,
            detectionEvidence: detection.evidence,
            variantHint: detection.variantHint,
            webEntryRelativePath: detection.webEntryRelativePath,
            storageMode: .localSandbox,
            sandboxRelativePath: folderName
        )
        upsert(entry)
        return entry
    }

    @discardableResult
    public func importSandboxFolder(from folderURL: URL, moveSource: Bool = true) throws -> GameEntry {
        let folderName = UUID().uuidString
        let destURL = gamesSandboxDirectory.appendingPathComponent(folderName, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: gamesSandboxDirectory, withIntermediateDirectories: true)
        if moveSource {
            try fm.moveItem(at: folderURL, to: destURL)
        } else {
            try fm.copyItem(at: folderURL, to: destURL)
        }
        let detection = EngineDetector.detect(at: destURL)
        let title = folderURL.lastPathComponent
        return registerSandboxGame(
            title: title.isEmpty ? "Imported Game" : title,
            folderName: folderName,
            detection: detection
        )
    }

    public func resolveLocation(for game: GameEntry) throws -> ResolvedGameLocation {
        switch game.storageMode {
        case .localSandbox:
            guard let rel = game.sandboxRelativePath else {
                throw GameLibraryError.missingStorageLocation
            }
            let url = gamesSandboxDirectory.appendingPathComponent(rel, isDirectory: true)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw GameLibraryError.missingStorageLocation
            }
            return ResolvedGameLocation(rootURL: url, isSecurityScoped: false, refreshedBookmarkData: nil)

        case .securityScopedBookmark:
            guard let data = game.bookmarkData else {
                throw GameLibraryError.missingStorageLocation
            }
            var isStale = false
            do {
                let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
                let accessed = url.startAccessingSecurityScopedResource()
                var refreshed: Data?
                if isStale {
                    refreshed = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
                    if let refreshed {
                        updateGame(id: game.id) { $0.bookmarkData = refreshed }
                    }
                }
                return ResolvedGameLocation(rootURL: url, isSecurityScoped: accessed, refreshedBookmarkData: refreshed)
            } catch {
                throw GameLibraryError.bookmarkResolutionFailed(error.localizedDescription)
            }
        }
    }

    public func rescanEngine(for gameID: UUID) throws {
        guard let game = games.first(where: { $0.id == gameID }) else { return }
        let loc = try resolveLocation(for: game)
        defer { loc.stopAccessIfNeeded() }
        let detection = EngineDetector.detect(at: loc.rootURL)
        updateGame(id: gameID) { item in
            item.detectedEngine = detection.engine
            item.detectionConfidence = detection.confidence
            item.detectionEvidence = detection.evidence
            item.variantHint = detection.variantHint
            item.webEntryRelativePath = detection.webEntryRelativePath
        }
    }

    public func markPlayed(id: UUID) {
        updateGame(id: id) { $0.lastPlayedAt = Date() }
    }

    public func updateGame(id: UUID, mutate: (inout GameEntry) -> Void) {
        guard let idx = games.firstIndex(where: { $0.id == id }) else { return }
        mutate(&games[idx])
        persist()
    }

    public func deleteGame(id: UUID, deleteSaveData: Bool = false) {
        guard let idx = games.firstIndex(where: { $0.id == id }) else { return }
        let removed = games.remove(at: idx)
        if removed.storageMode == .localSandbox, let rel = removed.sandboxRelativePath {
            let gameDir = gamesSandboxDirectory.appendingPathComponent(rel, isDirectory: true)
            try? FileManager.default.removeItem(at: gameDir)
        }
        if deleteSaveData {
            let fm = FileManager.default
            let webSaveDir = savesDirectory.appendingPathComponent(removed.id.uuidString, isDirectory: true)
            try? fm.removeItem(at: webSaveDir)
            if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
                let nativeSaveDir = docs.appendingPathComponent("GalNexusSaves/\(removed.id.uuidString)", isDirectory: true)
                try? fm.removeItem(at: nativeSaveDir)
            }
            if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
                let nativeCacheDir = caches.appendingPathComponent("GalCoreCache/\(removed.id.uuidString)", isDirectory: true)
                try? fm.removeItem(at: nativeCacheDir)
            }
        }
        persist()
    }

    private func upsert(_ entry: GameEntry) {
        games.insert(entry, at: 0)
        persist()
    }

    private func load() {
        guard let data = try? Data(contentsOf: libraryFileURL) else {
            games = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        games = (try? decoder.decode([GameEntry].self, from: data)) ?? []
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(games) else { return }
        try? data.write(to: libraryFileURL, options: .atomic)
    }
}
