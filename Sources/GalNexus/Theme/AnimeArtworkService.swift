import Foundation
import ImageIO
import SwiftUI
import UIKit

public enum AnimeArtProvider: String, CaseIterable, Codable, Identifiable {
    case auto = "auto"
    case nekosBestWaifu = "nekos_waifu"
    case nekosBestNeko = "nekos_neko"
    case nekosBestKitsune = "nekos_kitsune"
    case loliapi = "loliapi"
    case alcy = "alcy"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "智能轮换（SFW 二次元精选）"
        case .nekosBestWaifu: return "Nekos.best · Waifu 立绘"
        case .nekosBestNeko: return "Nekos.best · 猫耳娘"
        case .nekosBestKitsune: return "Nekos.best · 狐耳娘"
        case .loliapi: return "LoliAPI · 16:9 横屏插画"
        case .alcy: return "Alcy · 二次元壁纸"
        }
    }

    public var requestURL: URL? {
        switch self {
        case .auto, .nekosBestWaifu:
            return URL(string: "https://nekos.best/api/v2/waifu")
        case .nekosBestNeko:
            return URL(string: "https://nekos.best/api/v2/neko")
        case .nekosBestKitsune:
            return URL(string: "https://nekos.best/api/v2/kitsune")
        case .loliapi:
            return URL(string: "https://www.loliapi.com/acg/?type=json")
        case .alcy:
            return URL(string: "https://t.alcy.cc/ycy?json")
        }
    }
}

public struct AnimeArtworkItem: Equatable, Codable, Sendable {
    public let imageURL: URL
    public let artistName: String?
    public let sourceURL: URL?
    public let providerName: String

    public init(imageURL: URL, artistName: String?, sourceURL: URL?, providerName: String) {
        self.imageURL = imageURL
        self.artistName = artistName
        self.sourceURL = sourceURL
        self.providerName = providerName
    }
}

@MainActor
public final class AnimeArtworkService: ObservableObject {
    @Published public var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled && heroArtwork == nil {
                Task { await refreshHeroArtwork() }
            }
        }
    }

    @Published public var selectedProvider: AnimeArtProvider {
        didSet {
            UserDefaults.standard.set(selectedProvider.rawValue, forKey: Self.providerKey)
        }
    }

    @Published public private(set) var heroArtwork: AnimeArtworkItem?
    @Published public private(set) var heroImage: UIImage?
    @Published public private(set) var isLoadingHero: Bool = false
    @Published public private(set) var cacheSizeBytes: Int64 = 0
    @Published public private(set) var lastStatusNote: String = "待加载二次元壁纸"

    private let cacheDirectory: URL
    private let maxCacheBytes: Int64 = 40 * 1024 * 1024
    private var gameArtworks: [UUID: AnimeArtworkItem] = [:]
    private var inFlightGameIDs: Set<UUID> = []

    private static let enabledKey = "GalNexus.AnimeArt.Enabled"
    private static let providerKey = "GalNexus.AnimeArt.Provider"

    public init(cacheRootDirectory: URL? = nil) {
        let baseCache = cacheRootDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.cacheDirectory = baseCache.appendingPathComponent("GalNexusAnimeArt", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        if UserDefaults.standard.object(forKey: Self.enabledKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        }

        if let raw = UserDefaults.standard.string(forKey: Self.providerKey),
           let prov = AnimeArtProvider(rawValue: raw) {
            self.selectedProvider = prov
        } else {
            self.selectedProvider = .auto
        }

        refreshCacheSize()
        if isEnabled {
            Task { await refreshHeroArtwork() }
        }
    }

    nonisolated public static func parseArtworkPayload(_ data: Data, provider: AnimeArtProvider) -> AnimeArtworkItem? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let results = json["results"] as? [[String: Any]], let first = results.first,
               let urlStr = first["url"] as? String, let imgURL = URL(string: urlStr) {
                let artist = first["artist_name"] as? String
                let srcStr = first["source_url"] as? String
                return AnimeArtworkItem(
                    imageURL: imgURL,
                    artistName: artist,
                    sourceURL: srcStr.flatMap(URL.init(string:)),
                    providerName: provider == .auto ? "Nekos.best" : provider.displayName
                )
            }
            if let urlStr = json["url"] as? String, let imgURL = URL(string: urlStr) {
                return AnimeArtworkItem(
                    imageURL: imgURL,
                    artistName: nil,
                    sourceURL: nil,
                    providerName: provider.displayName
                )
            }
        }
        if let plain = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           plain.hasPrefix("http"),
           let imgURL = URL(string: plain) {
            return AnimeArtworkItem(
                imageURL: imgURL,
                artistName: nil,
                sourceURL: nil,
                providerName: provider.displayName
            )
        }
        return nil
    }

    public func refreshHeroArtwork() async {
        guard isEnabled, !isLoadingHero else { return }
        isLoadingHero = true
        defer { isLoadingHero = false }

        let candidates: [AnimeArtProvider] = selectedProvider == .auto
            ? [.loliapi, .nekosBestWaifu, .alcy, .nekosBestNeko]
            : [selectedProvider, .nekosBestWaifu, .alcy]

        for provider in candidates {
            guard let endpoint = provider.requestURL else { continue }
            if let item = await fetchMetadata(endpoint: endpoint, provider: provider),
               let img = await loadOrFetchDownsampledImage(from: item.imageURL, maxPixelSize: 1200) {
                self.heroArtwork = item
                self.heroImage = img
                self.lastStatusNote = item.artistName.map { "画师：\($0)" } ?? "来源：\(item.providerName)"
                return
            }
        }
        lastStatusNote = "当前离线或 API 限流，已启用内置星空渐变"
    }

    public func resolveLocalCoverURL(in gameRoot: URL?) -> URL? {
        guard let gameRoot else { return nil }
        let candidates = [
            "cover.png", "cover.jpg", "cover.jpeg", "cover.webp",
            "icon.png", "icon/icon.png", "www/icon/icon.png",
            "title.png", "title.jpg", "title.bmp", "default.png",
            "system/title.png", "data/system/title.png",
            "data/bgimage/title.jpg", "data/bgimage/title.png",
            "game/gui/window_icon.png", "game/gui/main_menu.png",
            "game/background/title.png", "game/background/title.jpg", "game/background/bg.png",
            "img/titles1/Castle.png", "www/img/titles1/Castle.png"
        ]
        let fm = FileManager.default
        for rel in candidates {
            let full = gameRoot.appendingPathComponent(rel)
            if fm.fileExists(atPath: full.path) {
                return full
            }
        }
        return nil
    }

    public func fetchGameFallbackArtworkIfNeeded(for gameID: UUID) async -> AnimeArtworkItem? {
        if let existing = gameArtworks[gameID] {
            return existing
        }
        guard isEnabled, !inFlightGameIDs.contains(gameID) else { return nil }
        inFlightGameIDs.insert(gameID)
        defer { inFlightGameIDs.remove(gameID) }

        let pool: [AnimeArtProvider] = [.nekosBestWaifu, .nekosBestNeko, .nekosBestKitsune, .loliapi]
        let idx = abs(gameID.hashValue) % pool.count
        let provider = selectedProvider == .auto ? pool[idx] : selectedProvider
        guard let endpoint = provider.requestURL else { return nil }

        if let item = await fetchMetadata(endpoint: endpoint, provider: provider) {
            _ = await loadOrFetchDownsampledImage(from: item.imageURL, maxPixelSize: 640)
            gameArtworks[gameID] = item
            return item
        }
        return nil
    }

    public func loadCachedImage(for url: URL, maxPixelSize: Int = 640) -> UIImage? {
        let path = cacheFileURL(for: url)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        return Self.downsampleImage(at: path, maxPixelSize: maxPixelSize)
    }

    public func loadOrFetchDownsampledImage(from url: URL, maxPixelSize: Int = 900) async -> UIImage? {
        if let cached = loadCachedImage(for: url, maxPixelSize: maxPixelSize) {
            return cached
        }
        do {
            var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 12)
            req.setValue("GalNexus/1.3 iOS", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty else {
                return nil
            }
            let dest = cacheFileURL(for: url)
            let img = await Task.detached(priority: .utility) { () -> UIImage? in
                try? data.write(to: dest, options: .atomic)
                return Self.downsampleImage(at: dest, maxPixelSize: maxPixelSize)
            }.value
            enforceCacheLimit()
            return img
        } catch {
            return nil
        }
    }

    public func clearCache() {
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        heroImage = nil
        heroArtwork = nil
        gameArtworks.removeAll()
        refreshCacheSize()
        lastStatusNote = "立绘缓存已清空"
    }

    private func fetchMetadata(endpoint: URL, provider: AnimeArtProvider) async -> AnimeArtworkItem? {
        do {
            var req = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            req.setValue("GalNexus/1.3 iOS", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return Self.parseArtworkPayload(data, provider: provider)
        } catch {
            return nil
        }
    }

    nonisolated public static func cacheFileKey(for remoteURL: URL) -> String {
        let bytes = Array(remoteURL.absoluteString.utf8)
        var h1: UInt64 = 0xcbf29ce484222325
        var h2: UInt64 = 0x84222325cbf29ce4
        let prime: UInt64 = 0x100000001b3
        for b in bytes {
            h1 ^= UInt64(b)
            h1 &*= prime
            h2 ^= UInt64(b &+ 0x9e)
            h2 &*= prime
        }
        return String(format: "%016llx%016llx.img", h1, h2)
    }

    private func cacheFileURL(for remoteURL: URL) -> URL {
        cacheDirectory.appendingPathComponent(Self.cacheFileKey(for: remoteURL))
    }

    private func refreshCacheSize() {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            cacheSizeBytes = 0
            return
        }
        cacheSizeBytes = urls.reduce(Int64(0)) { partial, url in
            let sz = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return partial + sz
        }
    }

    private func enforceCacheLimit() {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, size: Int64, date: Date)] = urls.map { url in
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return (url, Int64(vals?.fileSize ?? 0), vals?.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(Int64(0)) { $0 + $1.size }
        if total > maxCacheBytes {
            entries.sort { $0.date < $1.date }
            for entry in entries where total > maxCacheBytes {
                try? FileManager.default.removeItem(at: entry.url)
                total -= entry.size
            }
        }
        cacheSizeBytes = max(0, total)
    }

    nonisolated public static func downsampleImage(at fileURL: URL, maxPixelSize: Int) -> UIImage? {
        let sourceOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, sourceOpts) else {
            return nil
        }
        let thumbOpts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
