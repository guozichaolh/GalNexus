import SwiftUI

public struct LibraryView: View {
    @EnvironmentObject private var library: GameLibraryStore
    @EnvironmentObject private var jitManager: GalJITManager
    @Binding public var selectedTab: Int

    @State private var searchText: String = ""
    @State private var filterCamp: EngineCamp? = nil
    @State private var activePlayGame: GameEntry?
    @State private var editingGame: GameEntry?
    @State private var alertMessage: String?

    public init(selectedTab: Binding<Int>) {
        self._selectedTab = selectedTab
    }

    private var filteredGames: [GameEntry] {
        library.games.filter { game in
            if let filterCamp, game.effectiveEngine.camp != filterCamp {
                return false
            }
            if !searchText.isEmpty {
                let q = searchText.lowercased()
                return game.title.lowercased().contains(q) ||
                       game.effectiveEngine.displayName.lowercased().contains(q)
            }
            return true
        }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                campFilterStrip

                if filteredGames.isEmpty {
                    emptyStateView
                } else {
                    List {
                        ForEach(filteredGames) { game in
                            GameRowCard(game: game) {
                                activePlayGame = game
                            } onEdit: {
                                editingGame = game
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    library.deleteGame(id: game.id, deleteSaveData: false)
                                } label: {
                                    Label("移除", systemImage: "trash")
                                }
                                Button {
                                    editingGame = game
                                } label: {
                                    Label("设置", systemImage: "slider.horizontal.3")
                                }
                                .tint(.indigo)
                            }
                            .contextMenu {
                                Button {
                                    activePlayGame = game
                                } label: {
                                    Label("启动游戏", systemImage: "play.fill")
                                }
                                Button {
                                    editingGame = game
                                } label: {
                                    Label("引擎覆写 / 编码 / 手势", systemImage: "slider.horizontal.3")
                                }
                                Button {
                                    do {
                                        try library.rescanEngine(for: game.id)
                                    } catch {
                                        alertMessage = error.localizedDescription
                                    }
                                } label: {
                                    Label("重新识别引擎", systemImage: "arrow.clockwise")
                                }
                                Divider()
                                Button(role: .destructive) {
                                    library.deleteGame(id: game.id, deleteSaveData: false)
                                } label: {
                                    Label("从库中移除（保留存档）", systemImage: "trash")
                                }
                                Button(role: .destructive) {
                                    library.deleteGame(id: game.id, deleteSaveData: true)
                                } label: {
                                    Label("彻底移除（含本地存档）", systemImage: "trash.slash")
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("GalNexus")
            .searchable(text: $searchText, prompt: "搜索游戏名称或引擎")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        selectedTab = 2
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(jitManager.isEffectivelyEnabled ? Color.green : Color.blue)
                                .frame(width: 8, height: 8)
                            Text(jitManager.badgeText)
                                .font(.caption.bold())
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(.secondarySystemBackground), in: Capsule())
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        selectedTab = 1
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                }
            }
            .fullScreenCover(item: $activePlayGame) { game in
                PlayerContainerView(gameID: game.id)
            }
            .sheet(item: $editingGame) { game in
                GameDetailConfigSheet(gameID: game.id)
            }
            .alert("提示", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    private var campFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(title: "全部 (\(library.games.count))", camp: nil)
                filterChip(title: "阵营 A · Web", camp: .campA)
                filterChip(title: "阵营 B · 开源", camp: .campB)
                filterChip(title: "阵营 C · 经典", camp: .campC)
                filterChip(title: "阵营 D · 同人RPG", camp: .campD)
                filterChip(title: "阵营 E · 商业", camp: .campE)
                filterChip(title: "Tier 2 · Win32", camp: .tier2Win32)
                filterChip(title: "Tier 3 · Android", camp: .tier3Android)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func filterChip(title: String, camp: EngineCamp?) -> some View {
        let selected = filterCamp == camp
        return Button {
            filterCamp = camp
        } label: {
            Text(title)
                .font(.caption.bold())
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selected ? Color.accentColor : Color(.secondarySystemBackground), in: Capsule())
                .foregroundColor(selected ? .white : .primary)
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "sparkles.tv")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            Text("暂无游戏")
                .font(.title3.bold())
            Text("支持从「文件」App 原地零拷贝挂载游戏目录、流式解压 ZIP/RAR/7z，或通过局域网 Wi-Fi / WebDAV 传包。")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Button {
                selectedTab = 1
            } label: {
                Label("前往导入游戏", systemImage: "square.and.arrow.down")
                    .font(.headline)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        }
    }
}

private struct GameRowCard: View {
    let game: GameEntry
    let onPlay: () -> Void
    let onEdit: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(game.effectiveEngine.isPlayableInCurrentBuild ? Color.accentColor.opacity(0.18) : Color.orange.opacity(0.15))
                    .frame(width: 52, height: 52)
                Text(game.effectiveEngine.shortBadge)
                    .font(.caption2.bold())
                    .foregroundColor(game.effectiveEngine.isPlayableInCurrentBuild ? .accentColor : .orange)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(game.title)
                    .font(.headline)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(game.effectiveEngine.displayName)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if game.manualEngineOverride != nil {
                        Text("手动覆写")
                            .font(.caption2.bold())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.purple.opacity(0.2), in: Capsule())
                    }
                }

                HStack(spacing: 6) {
                    Label(game.storageMode == .securityScopedBookmark ? "原地书签" : "本地沙盒",
                          systemImage: game.storageMode == .securityScopedBookmark ? "link" : "internaldrive")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Text("·")
                        .foregroundColor(.secondary)
                    Text(game.effectiveEngine.targetPhaseLabel)
                        .font(.caption2.bold())
                        .foregroundColor(game.effectiveEngine.isPlayableInCurrentBuild ? .green : .orange)
                }
            }

            Spacer()

            Button(action: onEdit) {
                Image(systemName: "gearshape")
                    .foregroundColor(.secondary)
                    .padding(6)
            }
            .buttonStyle(.plain)

            Button(action: onPlay) {
                Image(systemName: "play.fill")
                    .font(.subheadline.bold())
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(game.effectiveEngine.isPlayableInCurrentBuild ? Color.accentColor : Color.gray, in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
    }
}
