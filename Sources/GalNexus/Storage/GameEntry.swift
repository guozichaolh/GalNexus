import Foundation

public enum GameStorageMode: String, Codable {
    case securityScopedBookmark
    case localSandbox
}

public struct GameEntry: Identifiable, Codable, Hashable {
    public let id: UUID
    public var title: String
    public var detectedEngine: EngineType
    public var manualEngineOverride: EngineType?
    public var detectionConfidence: Double
    public var detectionEvidence: [String]
    public var variantHint: String?
    public var webEntryRelativePath: String?
    public var storageMode: GameStorageMode
    public var bookmarkData: Data?
    public var sandboxRelativePath: String?
    public var encodingOverride: TextEncodingOption
    public var jitOverride: GameJITOverride
    public var customFontFileName: String?
    public var renpyForcePy2Compat: Bool?
    public var gestureProfile: GestureConfig
    public var createdAt: Date
    public var lastPlayedAt: Date?

    // v1.3.0 library enrichment fields
    public var isFavorite: Bool
    public var totalPlayTimeSeconds: TimeInterval
    public var customCoverFileName: String?
    public var tags: [String]
    public var userNotes: String

    public var effectiveEngine: EngineType {
        manualEngineOverride ?? detectedEngine
    }

    public var formattedPlayTime: String {
        if totalPlayTimeSeconds < 60 {
            return totalPlayTimeSeconds >= 1 ? "<1 分钟" : "未游玩"
        }
        let minutes = Int(totalPlayTimeSeconds / 60.0)
        if minutes < 60 {
            return "\(minutes) 分钟"
        }
        let hours = totalPlayTimeSeconds / 3600.0
        return String(format: "%.1f 小时", hours)
    }

    public init(
        id: UUID = UUID(),
        title: String,
        detectedEngine: EngineType,
        manualEngineOverride: EngineType? = nil,
        detectionConfidence: Double = 1.0,
        detectionEvidence: [String] = [],
        variantHint: String? = nil,
        webEntryRelativePath: String? = nil,
        storageMode: GameStorageMode,
        bookmarkData: Data? = nil,
        sandboxRelativePath: String? = nil,
        encodingOverride: TextEncodingOption = .auto,
        jitOverride: GameJITOverride = .inherit,
        customFontFileName: String? = nil,
        renpyForcePy2Compat: Bool? = nil,
        gestureProfile: GestureConfig? = nil,
        createdAt: Date = Date(),
        lastPlayedAt: Date? = nil,
        isFavorite: Bool = false,
        totalPlayTimeSeconds: TimeInterval = 0,
        customCoverFileName: String? = nil,
        tags: [String] = [],
        userNotes: String = ""
    ) {
        self.id = id
        self.title = title
        self.detectedEngine = detectedEngine
        self.manualEngineOverride = manualEngineOverride
        self.detectionConfidence = detectionConfidence
        self.detectionEvidence = detectionEvidence
        self.variantHint = variantHint
        self.webEntryRelativePath = webEntryRelativePath
        self.storageMode = storageMode
        self.bookmarkData = bookmarkData
        self.sandboxRelativePath = sandboxRelativePath
        self.encodingOverride = encodingOverride
        self.jitOverride = jitOverride
        self.customFontFileName = customFontFileName
        self.renpyForcePy2Compat = renpyForcePy2Compat
        self.gestureProfile = gestureProfile ?? GestureConfig.defaultConfig(for: manualEngineOverride ?? detectedEngine)
        self.createdAt = createdAt
        self.lastPlayedAt = lastPlayedAt
        self.isFavorite = isFavorite
        self.totalPlayTimeSeconds = max(0, totalPlayTimeSeconds)
        self.customCoverFileName = customCoverFileName
        self.tags = tags
        self.userNotes = userNotes
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, detectedEngine, manualEngineOverride, detectionConfidence, detectionEvidence
        case variantHint, webEntryRelativePath, storageMode, bookmarkData, sandboxRelativePath
        case encodingOverride, jitOverride, customFontFileName, renpyForcePy2Compat
        case gestureProfile, createdAt, lastPlayedAt
        case isFavorite, totalPlayTimeSeconds, customCoverFileName, tags, userNotes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        let det = try c.decode(EngineType.self, forKey: .detectedEngine)
        self.detectedEngine = det
        let man = try c.decodeIfPresent(EngineType.self, forKey: .manualEngineOverride)
        self.manualEngineOverride = man
        self.detectionConfidence = try c.decodeIfPresent(Double.self, forKey: .detectionConfidence) ?? 1.0
        self.detectionEvidence = try c.decodeIfPresent([String].self, forKey: .detectionEvidence) ?? []
        self.variantHint = try c.decodeIfPresent(String.self, forKey: .variantHint)
        self.webEntryRelativePath = try c.decodeIfPresent(String.self, forKey: .webEntryRelativePath)
        self.storageMode = try c.decode(GameStorageMode.self, forKey: .storageMode)
        self.bookmarkData = try c.decodeIfPresent(Data.self, forKey: .bookmarkData)
        self.sandboxRelativePath = try c.decodeIfPresent(String.self, forKey: .sandboxRelativePath)
        self.encodingOverride = try c.decodeIfPresent(TextEncodingOption.self, forKey: .encodingOverride) ?? .auto
        self.jitOverride = try c.decodeIfPresent(GameJITOverride.self, forKey: .jitOverride) ?? .inherit
        self.customFontFileName = try c.decodeIfPresent(String.self, forKey: .customFontFileName)
        self.renpyForcePy2Compat = try c.decodeIfPresent(Bool.self, forKey: .renpyForcePy2Compat)
        self.gestureProfile = try c.decodeIfPresent(GestureConfig.self, forKey: .gestureProfile) ?? GestureConfig.defaultConfig(for: man ?? det)
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.lastPlayedAt = try c.decodeIfPresent(Date.self, forKey: .lastPlayedAt)
        self.isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        self.totalPlayTimeSeconds = max(0, try c.decodeIfPresent(TimeInterval.self, forKey: .totalPlayTimeSeconds) ?? 0)
        self.customCoverFileName = try c.decodeIfPresent(String.self, forKey: .customCoverFileName)
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.userNotes = try c.decodeIfPresent(String.self, forKey: .userNotes) ?? ""
    }
}

public enum GameLibrarySortOption: String, CaseIterable, Codable, Identifiable {
    case lastPlayed
    case favoritesFirst
    case playTime
    case title
    case dateAdded

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lastPlayed: return "最近游玩"
        case .favoritesFirst: return "收藏置顶"
        case .playTime: return "游玩时长"
        case .title: return "名称排序"
        case .dateAdded: return "导入时间"
        }
    }
}
