import Foundation
import UIKit

@MainActor
public final class AppContainer: ObservableObject {
    public let coreBridge: GalCoreBridge
    public let jitManager: GalJITManager
    public let encodingService: EncodingService
    public let memoryManager: MemoryBudgetManager
    public let libraryStore: GameLibraryStore
    public let archiveService: ArchiveImportService
    public let wifiServer: WiFiTransferServer
    public let artworkService: AnimeArtworkService
    public let themeManager: AnimeThemeManager
    public let controllerManager: PhysicalControllerManager
    public let keyboardBridge: HardwareKeyboardBridge
    @Published public var pendingIncomingURL: URL?

    public init() {
        self.coreBridge = GalCoreBridge()
        self.jitManager = GalJITManager()
        self.encodingService = EncodingService()
        self.memoryManager = MemoryBudgetManager()
        self.libraryStore = GameLibraryStore()
        self.archiveService = ArchiveImportService()
        self.wifiServer = WiFiTransferServer()
        self.artworkService = AnimeArtworkService()
        self.themeManager = AnimeThemeManager.shared
        self.controllerManager = PhysicalControllerManager()
        self.keyboardBridge = HardwareKeyboardBridge()
    }

    public func handleScenePhaseChange(isActive: Bool, isBackground: Bool) {
        if isActive {
            jitManager.refreshStatus(reason: .foregroundBecameActive)
            memoryManager.refresh()
            let effectiveEnabled = jitManager.effectiveJITEnabled(for: coreBridge.currentActiveJITOverride)
            coreBridge.notifyActiveCoreJITChanged(
                available: jitManager.isAvailable,
                enabled: effectiveEnabled,
                cacheLimitMB: jitManager.jitCacheLimitMB
            )
        } else if isBackground {
            jitManager.markEnteredBackground()
        }
    }
}

@MainActor
public final class AppOrientationController {
    public static let shared = AppOrientationController()
    public var orientationLock: ScreenOrientationLock = .auto {
        didSet {
            applyCurrentOrientation()
        }
    }

    public var interfaceOrientationMask: UIInterfaceOrientationMask {
        switch orientationLock {
        case .auto: return .allButUpsideDown
        case .landscape: return .landscape
        case .portrait: return .portrait
        }
    }

    public func applyCurrentOrientation() {
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        if #available(iOS 16.0, *) {
            windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: interfaceOrientationMask)) { _ in }
        }
        windowScene.windows.forEach { $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
    }
}
