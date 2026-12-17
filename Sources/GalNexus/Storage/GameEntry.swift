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

    public var effectiveEngine: EngineType {
        manualEngineOverride ?? detectedEngine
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
        lastPlayedAt: Date? = nil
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
    }
}
