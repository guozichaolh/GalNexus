import CoreText
import SwiftUI
import UIKit

public struct MainTabView: View {
    @ObservedObject public var container: AppContainer
    @EnvironmentObject private var themeManager: AnimeThemeManager
    @State private var selectedTab: Int = 0

    public init(container: AppContainer) {
        self.container = container
    }

    public var body: some View {
        TabView(selection: $selectedTab) {
            LibraryView(selectedTab: $selectedTab)
                .tabItem {
                    Label("游戏书架", systemImage: "books.vertical.fill")
                }
                .tag(0)

            ImportHubView(onImportedGoToLibrary: { selectedTab = 0 })
                .tabItem {
                    Label("传包导入", systemImage: "square.and.arrow.down.fill")
                }
                .tag(1)

            JITControlCenterView()
                .tabItem {
                    Label("模拟与性能", systemImage: "gamecontroller.fill")
                }
                .tag(2)

            FontManagerView()
                .tabItem {
                    Label("字体编码", systemImage: "textformat.alt")
                }
                .tag(3)
        }
        .tint(themeManager.accentPrimary)
        .preferredColorScheme(themeManager.appearanceMode.colorScheme)
        .onChange(of: container.pendingIncomingURL) { url in
            guard let url else { return }
            let ext = url.pathExtension.lowercased()
            if ext == "ttf" || ext == "otf" || ext == "ttc" {
                if let imported = try? container.encodingService.importFont(from: url) {
                    CTFontManagerRegisterFontsForURL(imported.fileURL as CFURL, .process, nil)
                }
                container.pendingIncomingURL = nil
                selectedTab = 3
            } else {
                selectedTab = 1
            }
        }
    }
}
