import SwiftUI

private struct StorageBackupFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

public struct StorageManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: GameLibraryStore
    @EnvironmentObject private var artworkService: AnimeArtworkService
    @EnvironmentObject private var themeManager: AnimeThemeManager

    @State private var isScanning = true
    @State private var gamesBytes: Int64 = 0
    @State private var savesBytes: Int64 = 0
    @State private var screenshotsBytes: Int64 = 0
    @State private var cacheBytes: Int64 = 0
    @State private var statusMessage: String?
    @State private var exportItem: StorageBackupFileItem?

    public init() {}

    public var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView()

                ScrollView {
                    VStack(spacing: 16) {
                        AnimeGlassCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Label("磁盘空间占用明细", systemImage: "internaldrive.fill")
                                    .font(AnimeFont.sectionTitle)
                                    .foregroundColor(AnimeColors.skyCyan)

                                if isScanning {
                                    HStack(spacing: 10) {
                                        ProgressView().tint(AnimeColors.sakuraPink)
                                        Text("正在统计本地存储…")
                                            .font(AnimeFont.body)
                                            .foregroundColor(AnimeColors.textSecondary)
                                    }
                                } else {
                                    storageRow("沙盒游戏本体", bytes: gamesBytes, tint: AnimeColors.sakuraPink)
                                    storageRow("原生与 Web 存档", bytes: savesBytes, tint: AnimeColors.mintEmerald)
                                    storageRow("截图相册", bytes: screenshotsBytes, tint: AnimeColors.starlightViolet)
                                    storageRow("可清理缓存与临时文件", bytes: cacheBytes, tint: AnimeColors.amberStar)
                                    Divider()
                                    storageRow("合计占用", bytes: gamesBytes + savesBytes + screenshotsBytes + cacheBytes, tint: AnimeColors.textPrimary)
                                }

                                Button {
                                    clearCaches()
                                } label: {
                                    Label("一键清理引擎缓存与立绘缓存（保留游戏与存档）", systemImage: "trash.circle.fill")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(AnimePrimaryButtonStyle(colors: [AnimeColors.mintEmerald, AnimeColors.skyCyan]))
                                .disabled(isScanning)
                            }
                        }

                        AnimeGlassCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Label("游戏库批量维护", systemImage: "wrench.and.screwdriver.fill")
                                    .font(AnimeFont.sectionTitle)
                                    .foregroundColor(AnimeColors.sakuraPink)

                                Button {
                                    let count = library.rescanAllGames()
                                    statusMessage = "已重新识别 \(count) 款游戏的引擎特征"
                                } label: {
                                    Label("批量重新扫描全部游戏引擎", systemImage: "arrow.clockwise")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(AnimePrimaryButtonStyle(colors: [AnimeColors.starlightViolet, AnimeColors.sakuraPink]))

                                Button {
                                    let count = library.applyGlobalDefaultProfileToAllGames()
                                    statusMessage = count > 0
                                        ? "已将全局默认配置同步至 \(count) 款游戏"
                                        : "尚未保存全局默认配置，请先在游戏设置中保存"
                                } label: {
                                    Label("将全局默认配置同步至全库游戏", systemImage: "slider.horizontal.3")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(AnimePrimaryButtonStyle(colors: [AnimeColors.skyCyan, AnimeColors.starlightViolet]))

                                Button {
                                    exportLibraryBackup()
                                } label: {
                                    Label("导出游戏库元数据与攻略笔记备份 (.json)", systemImage: "square.and.arrow.up")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .tint(AnimeColors.mintEmerald)
                                .font(AnimeFont.bodyBold)
                            }
                        }

                        if let statusMessage {
                            AnimeGlassCard(padding: 12) {
                                HStack(spacing: 8) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(AnimeColors.mintEmerald)
                                    Text(statusMessage)
                                        .font(AnimeFont.bodyBold)
                                        .foregroundColor(AnimeColors.textPrimary)
                                    Spacer()
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("存储与库维护")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .font(AnimeFont.bodyBold)
                }
            }
            .task {
                await refreshUsage()
            }
            .sheet(item: $exportItem) { item in
                ShareActivitySheet(activityItems: [item.url])
            }
            .preferredColorScheme(themeManager.appearanceMode.colorScheme)
        }
    }

    private func storageRow(_ title: String, bytes: Int64, tint: Color) -> some View {
        HStack {
            Text(title)
                .font(AnimeFont.body)
                .foregroundColor(AnimeColors.textPrimary)
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                .font(AnimeFont.badge)
                .foregroundColor(tint)
        }
    }

    private func refreshUsage() async {
        isScanning = true
        let gamesDir = library.gamesSandboxDirectory
        let webSavesDir = library.savesDirectory
        let result = await Task.detached(priority: .utility) { () -> (Int64, Int64, Int64, Int64) in
            let fm = FileManager.default
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first

            let gBytes = Self.directorySize(gamesDir, fm: fm)
            var sBytes = Self.directorySize(webSavesDir, fm: fm)
            if let docs {
                sBytes += Self.directorySize(docs.appendingPathComponent("GalNexusSaves"), fm: fm)
            }
            let shotBytes = docs.map { Self.directorySize($0.appendingPathComponent("Screenshots"), fm: fm) } ?? 0
            var cBytes: Int64 = 0
            if let caches {
                cBytes += Self.directorySize(caches.appendingPathComponent("GalCoreCache"), fm: fm)
                cBytes += Self.directorySize(caches.appendingPathComponent("GalNexusAnimeArt"), fm: fm)
            }
            return (gBytes, sBytes, shotBytes, cBytes)
        }.value

        gamesBytes = result.0
        savesBytes = result.1
        screenshotsBytes = result.2
        cacheBytes = result.3
        isScanning = false
    }

    private func clearCaches() {
        let before = cacheBytes
        artworkService.clearCache()
        let fm = FileManager.default
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let coreCache = caches.appendingPathComponent("GalCoreCache", isDirectory: true)
            try? fm.removeItem(at: coreCache)
            try? fm.createDirectory(at: coreCache, withIntermediateDirectories: true)
        }
        Task {
            await refreshUsage()
            let freed = max(0, before - cacheBytes)
            statusMessage = "已清理缓存，释放约 \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file))"
        }
    }

    private func exportLibraryBackup() {
        guard let data = library.exportLibraryBackupJSON() else {
            statusMessage = "导出失败"
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("GalNexus-Library-Backup-\(Int(Date().timeIntervalSince1970)).json")
        do {
            try data.write(to: url, options: .atomic)
            exportItem = StorageBackupFileItem(url: url)
        } catch {
            statusMessage = "写入备份文件失败: \(error.localizedDescription)"
        }
    }

    nonisolated private static func directorySize(_ dir: URL, fm: FileManager) -> Int64 {
        guard fm.fileExists(atPath: dir.path),
              let enumerator = fm.enumerator(
                  at: dir,
                  includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                  options: []
              ) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
}
