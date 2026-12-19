import Foundation
import UIKit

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
    @Published public var sortOption: GameLibrarySortOption {
        didSet {
            defaults.set(sortOption.rawValue, forKey: Self.sortOptionKey)
        }
    }

    public let rootDirectory: URL
    public let gamesSandboxDirectory: URL
    public let savesDirectory: URL
    public let coversDirectory: URL
    private let libraryFileURL: URL
    private let globalDefaultProfileURL: URL
    private let defaults: UserDefaults
    private static let sortOptionKey = "galnexus.library.sort_option"

    public init(baseDirectory: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let appSupport = baseDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.rootDirectory = appSupport.appendingPathComponent("GalNexus", isDirectory: true)
        self.gamesSandboxDirectory = rootDirectory.appendingPathComponent("Games", isDirectory: true)
        self.savesDirectory = rootDirectory.appendingPathComponent("Saves", isDirectory: true)
        self.coversDirectory = rootDirectory.appendingPathComponent("Covers", isDirectory: true)
        self.libraryFileURL = rootDirectory.appendingPathComponent("library.json")
        self.globalDefaultProfileURL = rootDirectory.appendingPathComponent("default_emulator_profile.json")
        if let raw = defaults.string(forKey: Self.sortOptionKey),
           let parsed = GameLibrarySortOption(rawValue: raw) {
            self.sortOption = parsed
        } else {
            self.sortOption = .lastPlayed
        }

        try? FileManager.default.createDirectory(at: gamesSandboxDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: savesDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: coversDirectory, withIntermediateDirectories: true)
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
        var defaultGesture = GestureConfig.defaultConfig(for: detection.engine)
        if let globalProfile = loadGlobalDefaultEmulatorProfile() {
            defaultGesture.emulatorProfile = globalProfile
        }
        let entry = GameEntry(
            title: title.isEmpty ? url.lastPathComponent : title,
            detectedEngine: detection.engine,
            detectionConfidence: detection.confidence,
            detectionEvidence: detection.evidence,
            variantHint: detection.variantHint,
            webEntryRelativePath: detection.webEntryRelativePath,
            storageMode: .securityScopedBookmark,
            bookmarkData: bookmark,
            gestureProfile: defaultGesture
        )
        upsert(entry)
        return entry
    }

    @discardableResult
    public func registerSandboxGame(title: String, folderName: String, detection: EngineDetectionResult) -> GameEntry {
        var defaultGesture = GestureConfig.defaultConfig(for: detection.engine)
        if let globalProfile = loadGlobalDefaultEmulatorProfile() {
            defaultGesture.emulatorProfile = globalProfile
        }
        let entry = GameEntry(
            title: title,
            detectedEngine: detection.engine,
            detectionConfidence: detection.confidence,
            detectionEvidence: detection.evidence,
            variantHint: detection.variantHint,
            webEntryRelativePath: detection.webEntryRelativePath,
            storageMode: .localSandbox,
            sandboxRelativePath: folderName,
            gestureProfile: defaultGesture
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

    public func toggleFavorite(id: UUID) {
        updateGame(id: id) { $0.isFavorite.toggle() }
    }

    public func recordPlayDuration(id: UUID, seconds: TimeInterval) {
        guard seconds >= 1.0 else { return }
        updateGame(id: id) { $0.totalPlayTimeSeconds += seconds }
    }

    public func customCoverURL(for game: GameEntry) -> URL? {
        guard let name = game.customCoverFileName, !name.isEmpty else { return nil }
        let url = coversDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    @discardableResult
    public func setCustomCover(for id: UUID, fromImageURL sourceURL: URL) -> Bool {
        guard let idx = games.firstIndex(where: { $0.id == id }) else { return false }
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
        guard let img = AnimeArtworkService.downsampleImage(at: sourceURL, maxPixelSize: 720),
              let jpeg = img.jpegData(compressionQuality: 0.85) else {
            return false
        }
        let fileName = "\(id.uuidString).jpg"
        let dest = coversDirectory.appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(at: coversDirectory, withIntermediateDirectories: true)
            try jpeg.write(to: dest, options: .atomic)
            games[idx].customCoverFileName = fileName
            persist()
            return true
        } catch {
            return false
        }
    }

    public func clearCustomCover(for id: UUID) {
        guard let idx = games.firstIndex(where: { $0.id == id }) else { return }
        if let name = games[idx].customCoverFileName {
            try? FileManager.default.removeItem(at: coversDirectory.appendingPathComponent(name))
        }
        games[idx].customCoverFileName = nil
        persist()
    }

    public func saveGlobalDefaultEmulatorProfile(_ profile: EmulatorControlProfile) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        try? FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try? data.write(to: globalDefaultProfileURL, options: .atomic)
    }

    public func loadGlobalDefaultEmulatorProfile() -> EmulatorControlProfile? {
        guard let data = try? Data(contentsOf: globalDefaultProfileURL) else { return nil }
        return try? JSONDecoder().decode(EmulatorControlProfile.self, from: data)
    }

    @discardableResult
    public func applyGlobalDefaultProfileToAllGames() -> Int {
        guard let profile = loadGlobalDefaultEmulatorProfile() else { return 0 }
        for idx in games.indices {
            games[idx].gestureProfile.emulatorProfile = profile
        }
        persist()
        return games.count
    }

    @discardableResult
    public func rescanAllGames() -> Int {
        var rescanned = 0
        for game in games {
            if (try? rescanEngine(for: game.id)) != nil {
                rescanned += 1
            }
        }
        return rescanned
    }

    public func exportLibraryBackupJSON() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(games)
    }

    public func sortedGames(from input: [GameEntry]? = nil) -> [GameEntry] {
        let list = input ?? games
        switch sortOption {
        case .lastPlayed:
            return list.sorted {
                let d0 = $0.lastPlayedAt ?? $0.createdAt
                let d1 = $1.lastPlayedAt ?? $1.createdAt
                return d0 > d1
            }
        case .favoritesFirst:
            return list.sorted {
                if $0.isFavorite != $1.isFavorite { return $0.isFavorite && !$1.isFavorite }
                let d0 = $0.lastPlayedAt ?? $0.createdAt
                let d1 = $1.lastPlayedAt ?? $1.createdAt
                return d0 > d1
            }
        case .playTime:
            return list.sorted { $0.totalPlayTimeSeconds > $1.totalPlayTimeSeconds }
        case .title:
            return list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .dateAdded:
            return list.sorted { $0.createdAt > $1.createdAt }
        }
    }

    public var mostRecentlyPlayedGame: GameEntry? {
        games
            .filter { $0.lastPlayedAt != nil && $0.effectiveEngine.isPlayableInCurrentBuild }
            .sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
            .first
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
        if let coverName = removed.customCoverFileName {
            try? FileManager.default.removeItem(at: coversDirectory.appendingPathComponent(coverName))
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
