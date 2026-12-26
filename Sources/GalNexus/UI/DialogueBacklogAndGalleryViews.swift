import SwiftUI
import UIKit

public struct ShareActivitySheet: UIViewControllerRepresentable {
    public let activityItems: [Any]

    public init(activityItems: [Any]) {
        self.activityItems = activityItems
    }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    public func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

public struct SystemDictionarySheet: UIViewControllerRepresentable {
    public let term: String

    public init(term: String) {
        self.term = term
    }

    public func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }

    public func updateUIViewController(_ uiViewController: UIReferenceLibraryViewController, context: Context) {}
}

private struct IdentifiableSharePayload: Identifiable {
    let id = UUID()
    let items: [Any]
}

private struct IdentifiableLookupTerm: Identifiable {
    let id = UUID()
    let term: String
}

public struct DialogueBacklogSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var themeManager: AnimeThemeManager
    public let entries: [DialogueHookEvent]

    @State private var copiedToast: String?
    @State private var sharePayload: IdentifiableSharePayload?
    @State private var lookupTerm: IdentifiableLookupTerm?
    @State private var customTerm: String = ""

    public init(entries: [DialogueHookEvent]) {
        self.entries = entries
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView()

                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("输入日/中文词汇调用系统离线词典", text: $customTerm)
                            .font(AnimeFont.body)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        Button("查词") {
                            let clean = customTerm.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !clean.isEmpty {
                                lookupTerm = IdentifiableLookupTerm(term: clean)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AnimeColors.starlightViolet)
                        .font(AnimeFont.badge)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)

                    if entries.isEmpty {
                        Spacer()
                        Text("暂无捕获到的对白记录")
                            .font(AnimeFont.body)
                            .foregroundColor(AnimeColors.textSecondary)
                        Spacer()
                    } else {
                        List(entries.reversed()) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                if !item.speaker.isEmpty {
                                    Text(item.speaker)
                                        .font(AnimeFont.badge)
                                        .foregroundColor(AnimeColors.sakuraPink)
                                }
                                Text(item.text)
                                    .font(AnimeFont.body)
                                    .foregroundColor(AnimeColors.textPrimary)
                                HStack(spacing: 12) {
                                    Button {
                                        UIPasteboard.general.string = item.text
                                        copiedToast = "已复制对白"
                                    } label: {
                                        Label("复制", systemImage: "doc.on.doc")
                                            .font(AnimeFont.badge)
                                    }
                                    .buttonStyle(.borderless)
                                    .tint(AnimeColors.skyCyan)

                                    Button {
                                        let candidate = String(item.text.prefix(24)).trimmingCharacters(in: .whitespacesAndNewlines)
                                        customTerm = candidate
                                        if !candidate.isEmpty {
                                            lookupTerm = IdentifiableLookupTerm(term: candidate)
                                        }
                                    } label: {
                                        Label("离线查词", systemImage: "character.book.closed.fill")
                                            .font(AnimeFont.badge)
                                    }
                                    .buttonStyle(.borderless)
                                    .tint(AnimeColors.mintEmerald)
                                }
                            }
                            .padding(.vertical, 4)
                            .listRowBackground(AnimeColors.cardSurface.opacity(0.65))
                        }
                        .scrollContentBackground(.hidden)
                    }
                }
            }
            .navigationTitle("文本 Hook 履历")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !entries.isEmpty {
                        Button("导出 TXT") {
                            exportDialogueLog()
                        }
                        .font(AnimeFont.bodyBold)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                        .font(AnimeFont.bodyBold)
                }
            }
            .sheet(item: $sharePayload) { payload in
                ShareActivitySheet(activityItems: payload.items)
            }
            .sheet(item: $lookupTerm) { lookup in
                SystemDictionarySheet(term: lookup.term)
            }
            .overlay(alignment: .bottom) {
                if let msg = copiedToast {
                    Text(msg)
                        .font(AnimeFont.badge)
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(AnimeColors.cardSurface, in: Capsule())
                        .padding(.bottom, 20)
                }
            }
            .preferredColorScheme(themeManager.appearanceMode.colorScheme)
        }
    }

    private func exportDialogueLog() {
        let content = entries.map { ev in
            ev.speaker.isEmpty ? ev.text : "[\(ev.speaker)] \(ev.text)"
        }.joined(separator: "\n")
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("GalNexus-Backlog-\(Int(Date().timeIntervalSince1970)).txt")
        do {
            try content.write(to: tmpURL, atomically: true, encoding: .utf8)
            sharePayload = IdentifiableSharePayload(items: [tmpURL])
        } catch {
            copiedToast = "导出失败"
        }
    }
}

private struct ScreenshotFileItem: Identifiable {
    let id: String
    let url: URL
    let createdAt: Date
    let image: UIImage?
}

public struct ScreenshotGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var themeManager: AnimeThemeManager
    @State private var items: [ScreenshotFileItem] = []
    @State private var selectedItem: ScreenshotFileItem?
    @State private var sharePayload: IdentifiableSharePayload?

    private let columns = [
        GridItem(.adaptive(minimum: 160, maximum: 260), spacing: 14)
    ]

    public init() {}

    public var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView()

                if items.isEmpty {
                    AnimeGlassCard(padding: 24) {
                        VStack(spacing: 12) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 46))
                                .foregroundColor(AnimeColors.sakuraPink)
                            Text("还没有截图记录")
                                .font(AnimeFont.sectionTitle)
                                .foregroundColor(AnimeColors.textPrimary)
                            Text("游玩时点击快捷栏「截图」或使用快捷键 Cmd+K 即可保存精彩 CG。")
                                .font(AnimeFont.body)
                                .foregroundColor(AnimeColors.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(24)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(items) { item in
                                AnimeGlassCard(padding: 10) {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Group {
                                            if let img = item.image {
                                                Image(uiImage: img)
                                                    .resizable()
                                                    .scaledToFill()
                                            } else {
                                                Color.black.opacity(0.4)
                                            }
                                        }
                                        .frame(height: 112)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .onTapGesture { selectedItem = item }

                                        Text(Self.dateFormatter.string(from: item.createdAt))
                                            .font(AnimeFont.badge)
                                            .foregroundColor(AnimeColors.textSecondary)
                                            .lineLimit(1)

                                        HStack(spacing: 8) {
                                            Button {
                                                sharePayload = IdentifiableSharePayload(items: [item.url])
                                            } label: {
                                                Label("分享", systemImage: "square.and.arrow.up")
                                                    .font(AnimeFont.badge)
                                                    .frame(maxWidth: .infinity)
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .tint(AnimeColors.skyCyan)

                                            Button(role: .destructive) {
                                                try? FileManager.default.removeItem(at: item.url)
                                                reload()
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.system(size: 14, weight: .bold))
                                            }
                                            .buttonStyle(.bordered)
                                            .tint(AnimeColors.amberStar)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .navigationTitle("截图相册 (\(items.count))")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                        .font(AnimeFont.bodyBold)
                }
            }
            .onAppear { reload() }
            .sheet(item: $selectedItem) { item in
                NavigationStack {
                    ZStack {
                        Color.black.ignoresSafeArea()
                        if let img = item.image {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                        }
                    }
                    .navigationTitle(item.url.lastPathComponent)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("分享") {
                                sharePayload = IdentifiableSharePayload(items: [item.url])
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("关闭") { selectedItem = nil }
                        }
                    }
                }
            }
            .sheet(item: $sharePayload) { payload in
                ShareActivitySheet(activityItems: payload.items)
            }
            .preferredColorScheme(themeManager.appearanceMode.colorScheme)
        }
    }

    private func reload() {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            items = []
            return
        }
        let dir = docs.appendingPathComponent("Screenshots", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            items = []
            return
        }
        items = files
            .filter { $0.pathExtension.lowercased() == "png" || $0.pathExtension.lowercased() == "jpg" }
            .map { url in
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
                return ScreenshotFileItem(
                    id: url.path,
                    url: url,
                    createdAt: date,
                    image: UIImage(contentsOfFile: url.path)
                )
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df
    }()
}
