import SwiftUI
import UIKit
import UniformTypeIdentifiers

public struct SaveStateSlotInfo: Identifiable {
    public let id: Int
    public var slot: Int { id }
    public let exists: Bool
    public let updatedAt: Date?
    public let fileSizeBytes: Int64
    public let thumbnail: UIImage?

    public var isAutoSaveSlot: Bool {
        slot == EmulatorControlProfile.autoSaveSlotID
    }

    public var displayBadge: String {
        isAutoSaveSlot ? "自动存档" : "Slot \(slot)"
    }

    public init(
        slot: Int,
        exists: Bool,
        updatedAt: Date? = nil,
        fileSizeBytes: Int64 = 0,
        thumbnail: UIImage? = nil
    ) {
        self.id = slot
        self.exists = exists
        self.updatedAt = updatedAt
        self.fileSizeBytes = fileSizeBytes
        self.thumbnail = thumbnail
    }
}

private struct ExportableSaveFile: Identifiable {
    let id = UUID()
    let url: URL
}

public struct SaveStateDrawerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var themeManager: AnimeThemeManager

    public let title: String
    public let slotsProvider: () -> [SaveStateSlotInfo]
    public let onSaveSlot: (Int) -> Void
    public let onLoadSlot: (Int) -> Void
    public let onDeleteSlot: (Int) -> Void
    public let onExportSlotURL: ((Int) -> URL?)?
    public let onImportSlotURL: ((URL, Int) -> Bool)?
    public let canUndoSlot: ((Int) -> Bool)?
    public let onUndoSlot: ((Int) -> Void)?

    @State private var slots: [SaveStateSlotInfo] = []
    @State private var exportItem: ExportableSaveFile?
    @State private var showImportPicker = false
    @State private var importTargetSlot: Int = 0

    private let columns = [
        GridItem(.adaptive(minimum: 155, maximum: 240), spacing: 14)
    ]

    public init(
        title: String = "即时存档槽位 (Slot 0–5)",
        slotsProvider: @escaping () -> [SaveStateSlotInfo],
        onSaveSlot: @escaping (Int) -> Void,
        onLoadSlot: @escaping (Int) -> Void,
        onDeleteSlot: @escaping (Int) -> Void,
        onExportSlotURL: ((Int) -> URL?)? = nil,
        onImportSlotURL: ((URL, Int) -> Bool)? = nil,
        canUndoSlot: ((Int) -> Bool)? = nil,
        onUndoSlot: ((Int) -> Void)? = nil
    ) {
        self.title = title
        self.slotsProvider = slotsProvider
        self.onSaveSlot = onSaveSlot
        self.onLoadSlot = onLoadSlot
        self.onDeleteSlot = onDeleteSlot
        self.onExportSlotURL = onExportSlotURL
        self.onImportSlotURL = onImportSlotURL
        self.canUndoSlot = canUndoSlot
        self.onUndoSlot = onUndoSlot
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView()

                ScrollView {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(slots) { item in
                            AnimeGlassCard(padding: 12) {
                                VStack(alignment: .leading, spacing: 10) {
                                    ZStack(alignment: .topLeading) {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(Color.black.opacity(0.45))
                                            .frame(height: 98)
                                        if let img = item.thumbnail {
                                            Image(uiImage: img)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(height: 98)
                                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        } else {
                                            VStack(spacing: 6) {
                                                Image(systemName: item.exists ? "externaldrive.fill.badge.checkmark" : "plus.rectangle.on.rectangle")
                                                    .font(.system(size: 26, weight: .semibold))
                                                    .foregroundColor(item.exists ? AnimeColors.mintEmerald : AnimeColors.textSecondary.opacity(0.7))
                                                Text(item.exists ? "已保存" : "空槽位")
                                                    .font(AnimeFont.badge)
                                                    .foregroundColor(AnimeColors.textSecondary)
                                            }
                                            .frame(maxWidth: .infinity, minHeight: 98)
                                        }
                                        AnimePillBadge(
                                            item.displayBadge,
                                            tint: item.isAutoSaveSlot ? AnimeColors.mintEmerald : (item.exists ? AnimeColors.sakuraPink : AnimeColors.starlightViolet)
                                        )
                                        .padding(6)
                                    }

                                    if let date = item.updatedAt {
                                        Text(Self.dateFormatter.string(from: date))
                                            .font(AnimeFont.badge)
                                            .foregroundColor(AnimeColors.textSecondary)
                                            .lineLimit(1)
                                    } else {
                                        Text("点击保存当前进度")
                                            .font(AnimeFont.badge)
                                            .foregroundColor(AnimeColors.textSecondary.opacity(0.7))
                                            .lineLimit(1)
                                    }

                                    HStack(spacing: 8) {
                                        if !item.isAutoSaveSlot {
                                            Button("保存") {
                                                onSaveSlot(item.slot)
                                                refreshSlots()
                                            }
                                            .font(AnimeFont.badge)
                                            .foregroundColor(.white)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 8)
                                            .background(AnimeColors.sakuraPink.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                                        }

                                        if item.exists {
                                            Button("读取") {
                                                onLoadSlot(item.slot)
                                                dismiss()
                                            }
                                            .font(AnimeFont.badge)
                                            .foregroundColor(.white)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 8)
                                            .background(AnimeColors.skyCyan.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                                        }
                                    }

                                    if item.exists {
                                        if let canUndoSlot, let onUndoSlot, canUndoSlot(item.slot) {
                                            Button {
                                                onUndoSlot(item.slot)
                                                refreshSlots()
                                            } label: {
                                                Label("撤销上次覆盖", systemImage: "arrow.uturn.backward.circle")
                                                    .font(AnimeFont.badge)
                                                    .frame(maxWidth: .infinity)
                                            }
                                            .tint(AnimeColors.starlightViolet)
                                        }
                                        HStack(spacing: 8) {
                                            if let onExportSlotURL, let fileURL = onExportSlotURL(item.slot) {
                                                Button {
                                                    exportItem = ExportableSaveFile(url: fileURL)
                                                } label: {
                                                    Label("导出", systemImage: "square.and.arrow.up")
                                                        .font(AnimeFont.badge)
                                                        .frame(maxWidth: .infinity)
                                                }
                                                .tint(AnimeColors.mintEmerald)
                                            }
                                            Button(role: .destructive) {
                                                onDeleteSlot(item.slot)
                                                refreshSlots()
                                            } label: {
                                                Label("删除", systemImage: "trash")
                                                    .font(AnimeFont.badge)
                                                    .frame(maxWidth: .infinity)
                                            }
                                            .tint(AnimeColors.amberStar)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(title)
            .toolbar {
                if onImportSlotURL != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu("导入槽位") {
                            ForEach(0..<6, id: \.self) { slot in
                                Button("导入到 Slot \(slot)") {
                                    importTargetSlot = slot
                                    showImportPicker = true
                                }
                            }
                        }
                        .font(AnimeFont.bodyBold)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                        .font(AnimeFont.bodyBold)
                }
            }
            .onAppear {
                refreshSlots()
            }
            .sheet(item: $exportItem) { item in
                ShareActivitySheet(activityItems: [item.url])
            }
            .fileImporter(
                isPresented: $showImportPicker,
                allowedContentTypes: [.data, .json],
                allowsMultipleSelection: false
            ) { result in
                if case let .success(urls) = result, let picked = urls.first, let onImportSlotURL {
                    if onImportSlotURL(picked, importTargetSlot) {
                        refreshSlots()
                    }
                }
            }
            .preferredColorScheme(themeManager.appearanceMode.colorScheme)
        }
    }

    private func refreshSlots() {
        slots = slotsProvider()
    }

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm:ss"
        return df
    }()
}
