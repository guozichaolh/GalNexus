import SwiftUI

public struct LibraryView: View {
    @EnvironmentObject private var library: GameLibraryStore
    @EnvironmentObject private var jitManager: GalJITManager
    @EnvironmentObject private var coreBridge: GalCoreBridge
    @EnvironmentObject private var artworkService: AnimeArtworkService
    @EnvironmentObject private var themeManager: AnimeThemeManager
    @EnvironmentObject private var controllerManager: PhysicalControllerManager
    @Binding public var selectedTab: Int

    @State private var searchText: String = ""
    @State private var filterCamp: EngineCamp? = nil
    @State private var favoritesOnly: Bool = false
    @State private var activePlayGame: GameEntry?
    @State private var editingGame: GameEntry?
    @State private var showGallerySheet = false
    @State private var alertMessage: String?

    private let columns = [
        GridItem(.adaptive(minimum: 170, maximum: 280), spacing: 14)
    ]

    public init(selectedTab: Binding<Int>) {
        self._selectedTab = selectedTab
    }

    private var filteredGames: [GameEntry] {
        let matched = library.games.filter { game in
            if favoritesOnly && !game.isFavorite {
                return false
            }
            if let filterCamp, game.effectiveEngine.camp != filterCamp {
                return false
            }
            if !searchText.isEmpty {
                let q = searchText.lowercased()
                return game.title.lowercased().contains(q) ||
                       game.effectiveEngine.displayName.lowercased().contains(q) ||
                       game.tags.contains(where: { $0.lowercased().contains(q) })
            }
            return true
        }
        return library.sortedGames(from: matched)
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView(preset: themeManager.preset)

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        animeHeroBanner
                        if let recent = library.mostRecentlyPlayedGame, searchText.isEmpty, filterCamp == nil, !favoritesOnly {
                            featuredContinuePlayingCard(recent)
                        } else {
                            animeHeroBanner
                        }
                        campFilterStrip

                        if filteredGames.isEmpty {
                            emptyStateView
                        } else {
                            LazyVGrid(columns: columns, spacing: 14) {
                                ForEach(filteredGames) { game in
                                    AnimeGameGridCard(game: game) {
                                        activePlayGame = game
                                    } onEdit: {
                                        editingGame = game
                                    }
                                    .contextMenu {
                                        Button {
                                            activePlayGame = game
                                        } label: {
                                            Label("启动游戏", systemImage: "play.fill")
                                        }
                                        Button {
                                            library.toggleFavorite(id: game.id)
                                        } label: {
                                            Label(game.isFavorite ? "取消收藏" : "加入收藏", systemImage: game.isFavorite ? "star.slash" : "star.fill")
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
                            .padding(.horizontal, 16)
                            .padding(.bottom, 24)
                        }
                    }
                    .padding(.top, 8)
                }
                .refreshable {
                    if artworkService.isEnabled {
                        await artworkService.refreshHeroArtwork()
                    }
                }
            }
            .navigationTitle("GalNexus")
            .searchable(text: $searchText, prompt: "搜索游戏名称或引擎")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        selectedTab = 2
                    } label: {
                        AnimePillBadge(
                            jitManager.badgeText,
                            tint: jitManager.isEffectivelyEnabled ? AnimeColors.mintEmerald : AnimeColors.skyCyan,
                            systemImage: jitManager.isEffectivelyEnabled ? "bolt.fill" : "shield.fill"
                        )
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Menu {
                            Picker("排序方式", selection: $library.sortOption) {
                                ForEach(GameLibrarySortOption.allCases) { opt in
                                    Text(opt.displayName).tag(opt)
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(themeManager.accentPrimary)
                        }
                        Button {
                            showGallerySheet = true
                        } label: {
                            Image(systemName: "photo.on.rectangle")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(themeManager.accentPrimary)
                        }
                        Button {
                            selectedTab = 1
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(themeManager.accentPrimary)
                        }
                    }
                }
            }
            .fullScreenCover(item: $activePlayGame) { game in
                PlayerContainerView(gameID: game.id)
            }
            .sheet(item: $editingGame) { game in
                GameDetailConfigSheet(gameID: game.id)
            }
            .sheet(isPresented: $showGallerySheet) {
                ScreenshotGalleryView()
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

    private var animeHeroBanner: some View {
        ZStack(alignment: .bottomLeading) {
            ZStack {
                Color(uiColor: .secondarySystemGroupedBackground)
                if artworkService.isEnabled, let heroImg = artworkService.heroImage {
                    Image(uiImage: heroImg)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image("AnimeHeroBanner")
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(height: 196)
            .clipped()

            LinearGradient(
                colors: [.clear, Color.black.opacity(0.68)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center) {
                    Text("全能多引擎运行器")
                        .font(AnimeFont.heroTitle)
                        .foregroundColor(.white)

                    Spacer()

                    if artworkService.isEnabled {
                        Button {
                            Task { await artworkService.refreshHeroArtwork() }
                        } label: {
                            Image(systemName: artworkService.isLoadingHero ? "hourglass" : "arrow.clockwise")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(10)
                                .galLiquidGlass(in: Circle(), interactive: true)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Text("在库 \(library.games.count) 作 · \(coreBridge.registeredCores.count) 原生核 + Web")
                        .font(AnimeFont.badge)
                        .foregroundColor(Color.white.opacity(0.92))
                    if controllerManager.isConnected {
                        Label("手柄已连", systemImage: "gamecontroller.fill")
                            .font(AnimeFont.badge)
                            .foregroundColor(Color.white.opacity(0.92))
                    }
                }

                if artworkService.isEnabled, let artist = artworkService.heroArtwork?.artistName, !artist.isEmpty {
                    Text("画师：\(artist)")
                        .font(AnimeFont.subheadline)
                        .foregroundColor(Color.white.opacity(0.8))
                        .lineLimit(1)
                }
            }
            .padding(18)
        }
        .frame(height: 196)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
        )
        .padding(.horizontal, 16)
    }

    private func featuredContinuePlayingCard(_ game: GameEntry) -> some View {
        ZStack(alignment: .bottomLeading) {
            AnimeCoverArtworkView(game: game)
                .frame(height: 198)
                .clipped()

            LinearGradient(
                colors: [.clear, Color.black.opacity(0.74)],
                startPoint: .top,
                endPoint: .bottom
            )

            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("继续游玩")
                        .font(AnimeFont.badge)
                        .foregroundColor(Color.white.opacity(0.86))
                    Text(game.title)
                        .font(AnimeFont.heroTitle)
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text("\(game.effectiveEngine.displayName) · 已玩 \(game.formattedPlayTime)")
                        .font(AnimeFont.subheadline)
                        .foregroundColor(Color.white.opacity(0.84))
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    activePlayGame = game
                } label: {
                    Label("开始", systemImage: "play.fill")
                        .font(AnimeFont.bodyBold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .galLiquidGlass(in: Capsule(), interactive: true, tint: themeManager.accentPrimary)
                }
            }
            .padding(18)
        }
        .frame(height: 198)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
        )
        .padding(.horizontal, 16)
    }

    private var campFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GalGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    filterChip(title: "全部 \(library.games.count)", camp: nil)
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        favoritesOnly.toggle()
                    } label: {
                        Label("收藏", systemImage: favoritesOnly ? "star.fill" : "star")
                            .font(AnimeFont.badge)
                            .foregroundColor(favoritesOnly ? .white : AnimeColors.textPrimary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                favoritesOnly ? themeManager.accentPrimary : AnimeColors.pillSurface,
                                in: Capsule()
                            )
                    }
                    filterChip(title: "Web", camp: .campA)
                    filterChip(title: "开源主流", camp: .campB)
                    filterChip(title: "经典厂牌", camp: .campC)
                    filterChip(title: "同人 RPG", camp: .campD)
                    filterChip(title: "商业核心", camp: .campE)
                    filterChip(title: "Win32", camp: .tier2Win32)
                    filterChip(title: "Android", camp: .tier3Android)
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func filterChip(title: String, camp: EngineCamp?) -> some View {
        let selected = filterCamp == camp
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            filterCamp = camp
        } label: {
            Text(title)
                .font(AnimeFont.badge)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    selected ? themeManager.accentPrimary : AnimeColors.pillSurface,
                    in: Capsule()
                )
                .foregroundColor(selected ? .white : AnimeColors.textPrimary)
        }
    }

    private var emptyStateView: some View {
        AnimeGlassCard(padding: 26) {
            VStack(spacing: 16) {
                Image(systemName: "sparkles.tv.fill")
                    .font(.system(size: 54))
                    .foregroundStyle(
                        LinearGradient(colors: [AnimeColors.sakuraPink, AnimeColors.starlightViolet], startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                Text("还没有游戏哦")
                    .font(AnimeFont.pageTitle)
                    .foregroundColor(AnimeColors.textPrimary)
                Text("支持「文件」零拷贝挂载、ZIP/RAR/7z/APK 流式拆包、以及局域网 Wi-Fi / WebDAV 一键传包。")
                    .font(AnimeFont.body)
                    .foregroundColor(AnimeColors.textSecondary)
                    .multilineTextAlignment(.center)
                Button {
                    selectedTab = 1
                } label: {
                    Label("前往导入第一部作品", systemImage: "square.and.arrow.down.fill")
                }
                .buttonStyle(AnimePrimaryButtonStyle())
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }
}

private struct AnimeGameGridCard: View {
    let game: GameEntry
    let onPlay: () -> Void
    let onEdit: () -> Void

    var body: some View {
        AnimeGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                AnimeCoverArtworkView(game: game)
                    .frame(height: 126)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .onTapGesture(perform: onPlay)

                HStack(spacing: 6) {
                    if game.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(AnimeColors.amberStar)
                    }
                    Text(game.title)
                        .font(AnimeFont.cardTitle)
                        .foregroundColor(AnimeColors.textPrimary)
                        .lineLimit(2)
                }
                .frame(minHeight: 44, alignment: .topLeading)

                Text(game.totalPlayTimeSeconds >= 1 ? "\(game.effectiveEngine.displayName) · \(game.formattedPlayTime)" : game.effectiveEngine.displayName)
                    .font(AnimeFont.badge)
                    .foregroundColor(AnimeColors.textSecondary)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    Text(game.effectiveEngine.targetPhaseLabel)
                        .font(AnimeFont.badge)
                        .foregroundColor(game.effectiveEngine.isPlayableInCurrentBuild ? AnimeColors.mintEmerald : AnimeColors.amberStar)
                        .lineLimit(1)

                    Spacer()

                    Button(action: onEdit) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(AnimeColors.textSecondary)
                            .frame(width: 36, height: 36)
                            .background(AnimeColors.pillSurface, in: Circle())
                    }
                    .buttonStyle(.plain)

                    Button(action: onPlay) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 38, height: 38)
                            .background(
                                game.effectiveEngine.isPlayableInCurrentBuild
                                    ? AnimeThemeManager.shared.accentPrimary
                                    : Color.gray.opacity(0.6),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
