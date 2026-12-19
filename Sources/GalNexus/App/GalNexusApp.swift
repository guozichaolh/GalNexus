import SwiftUI
import UIKit

public final class GalNexusAppDelegate: NSObject, UIApplicationDelegate {
    public func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated {
            AppOrientationController.shared.interfaceOrientationMask
        }
    }
}

@main
public struct GalNexusApp: App {
    @UIApplicationDelegateAdaptor(GalNexusAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var container = AppContainer()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            MainTabView(container: container)
                .environmentObject(container)
                .environmentObject(container.jitManager)
                .environmentObject(container.libraryStore)
                .environmentObject(container.encodingService)
                .environmentObject(container.memoryManager)
                .environmentObject(container.coreBridge)
                .environmentObject(container.archiveService)
                .environmentObject(container.wifiServer)
                .environmentObject(container.artworkService)
                .environmentObject(container.themeManager)
                .environmentObject(container.controllerManager)
                .environmentObject(container.keyboardBridge)
                .onOpenURL { url in
                    container.pendingIncomingURL = url
                }
        }
        .onChange(of: scenePhase) { newPhase in
            switch newPhase {
            case .active:
                container.handleScenePhaseChange(isActive: true, isBackground: false)
            case .background:
                container.handleScenePhaseChange(isActive: false, isBackground: true)
            default:
                break
            }
        }
    }
}
