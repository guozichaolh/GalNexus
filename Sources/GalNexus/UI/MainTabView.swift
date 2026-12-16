import SwiftUI

public struct MainTabView: View {
    @ObservedObject public var container: AppContainer
    @State private var selectedTab: Int = 0

    public init(container: AppContainer) {
        self.container = container
    }

    public var body: some View {
        TabView(selection: $selectedTab) {
            LibraryView(selectedTab: $selectedTab)
                .tabItem {
                    Label("游戏库", systemImage: "books.vertical.fill")
                }
                .tag(0)

            ImportHubView(onImportedGoToLibrary: { selectedTab = 0 })
                .tabItem {
                    Label("导入", systemImage: "square.and.arrow.down.fill")
                }
                .tag(1)

            JITControlCenterView()
                .tabItem {
                    Label("JIT 与性能", systemImage: "bolt.shield.fill")
                }
                .tag(2)

            FontManagerView()
                .tabItem {
                    Label("字体与编码", systemImage: "textformat.alt")
                }
                .tag(3)
        }
    }
}
