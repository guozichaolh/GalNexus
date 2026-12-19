import SwiftUI
import UIKit
import UniformTypeIdentifiers

public struct ImportHubView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var library: GameLibraryStore
    @EnvironmentObject private var archiveService: ArchiveImportService
    @EnvironmentObject private var wifiServer: WiFiTransferServer

    public let onImportedGoToLibrary: () -> Void

    @State private var showFolderPicker = false
    @State private var showArchivePicker = false
    @State private var archiveEncoding: TextEncodingOption = .auto
    @State private var statusBanner: String?
    @State private var errorMessage: String?

    public init(onImportedGoToLibrary: @escaping () -> Void) {
        self.onImportedGoToLibrary = onImportedGoToLibrary
    }

    private static var archiveContentTypes: [UTType] {
        var types: [UTType] = [.zip, .html]
        if let rar = UTType(filenameExtension: "rar") { types.append(rar) }
        if let sevenZ = UTType(filenameExtension: "7z") { types.append(sevenZ) }
        if let tar = UTType(filenameExtension: "tar") { types.append(tar) }
        if let apk = UTType(filenameExtension: "apk") { types.append(apk) }
        if let xapk = UTType(filenameExtension: "xapk") { types.append(xapk) }
        return types
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView()

                ScrollView {
                    VStack(spacing: 16) {
                        if let statusBanner {
                            AnimeGlassCard {
                                HStack(spacing: 12) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 24))
                                        .foregroundColor(AnimeColors.mintEmerald)
                                    Text(statusBanner)
                                        .font(AnimeFont.bodyBold)
                                        .foregroundColor(AnimeColors.textPrimary)
                                    Spacer()
                                    Button("去游玩") {
                                        onImportedGoToLibrary()
                                    }
                                    .buttonStyle(AnimePrimaryButtonStyle())
                                }
                            }
                        }

                        AnimeGlassCard {
                            VStack(alignment: .leading, spacing: 14) {
                                Label("本地导入与零拷贝挂载", systemImage: "folder.badge.plus")
                                    .font(AnimeFont.sectionTitle)
                                    .foregroundColor(AnimeColors.sakuraPink)

                                Text("从「文件」App 原地读取游戏目录不占用双倍存储；或流式解压 ZIP / RAR / 7z / APK / XAPK。")
                                    .font(AnimeFont.body)
                                    .foregroundColor(AnimeColors.textSecondary)

                                HStack {
                                    Text("压缩包编码")
                                        .font(AnimeFont.bodyBold)
                                        .foregroundColor(AnimeColors.textPrimary)
                                    Spacer()
                                    Picker("压缩包文件名编码", selection: $archiveEncoding) {
                                        ForEach(TextEncodingOption.allCases) { opt in
                                            Text(opt.displayName).tag(opt)
                                        }
                                    }
                                    .tint(AnimeColors.skyCyan)
                                }

                                Button {
                                    showFolderPicker = true
                                } label: {
                                    Label("原地挂载游戏文件夹（零拷贝）", systemImage: "folder.fill")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(AnimePrimaryButtonStyle(colors: [AnimeColors.starlightViolet, AnimeColors.skyCyan]))

                                Button {
                                    showArchivePicker = true
                                } label: {
                                    Label("流式解压 ZIP / RAR / 7z / APK", systemImage: "doc.zipper")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(AnimePrimaryButtonStyle())
                                .disabled(archiveService.isExtracting)

                                if archiveService.isExtracting {
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack {
                                            ProgressView()
                                                .tint(AnimeColors.sakuraPink)
                                            Text("正在解包：\(archiveService.currentEntryName)")
                                                .font(AnimeFont.bodyBold)
                                                .foregroundColor(AnimeColors.textPrimary)
                                                .lineLimit(1)
                                            Spacer()
                                            Button("取消", role: .destructive) {
                                                archiveService.cancelCurrentExtraction()
                                            }
                                            .font(AnimeFont.badge)
                                        }
                                        Text("已解包 \(archiveService.entriesExtracted) 个文件 · \(ByteCountFormatter.string(fromByteCount: Int64(archiveService.bytesWritten), countStyle: .file))")
                                            .font(AnimeFont.subheadline)
                                            .foregroundColor(AnimeColors.textSecondary)
                                    }
                                    .padding(12)
                                    .background(AnimeColors.pillSurface, in: RoundedRectangle(cornerRadius: 12))
                                }
                            }
                        }

                        AnimeGlassCard {
                            VStack(alignment: .leading, spacing: 14) {
                                Toggle(isOn: Binding(
                                    get: { wifiServer.isRunning },
                                    set: { enabled in
                                        if enabled { wifiServer.start() } else { wifiServer.stop() }
                                    }
                                )) {
                                    Label("局域网 Wi-Fi & WebDAV 传包", systemImage: "wifi")
                                        .font(AnimeFont.sectionTitle)
                                        .foregroundColor(AnimeColors.skyCyan)
                                }
                                .tint(AnimeColors.sakuraPink)

                                Text("同一 Wi-Fi 下使用电脑浏览器访问上传页，或在资源管理器 / Finder 挂载 WebDAV 传整文件夹游戏。")
                                    .font(AnimeFont.body)
                                    .foregroundColor(AnimeColors.textSecondary)

                                if wifiServer.isRunning {
                                    VStack(alignment: .leading, spacing: 10) {
                                        urlRow(title: "网页上传", value: wifiServer.serverURLString)
                                        urlRow(title: "WebDAV", value: wifiServer.webDAVURLString)
                                        Button {
                                            UIPasteboard.general.string = wifiServer.serverURLString
                                            statusBanner = "已复制网页上传地址"
                                        } label: {
                                            Label("复制网页上传地址", systemImage: "doc.on.doc")
                                                .frame(maxWidth: .infinity)
                                        }
                                        .buttonStyle(AnimePrimaryButtonStyle(colors: [AnimeColors.skyCyan, AnimeColors.starlightViolet]))
                                    }
                                    .padding(12)
                                    .background(AnimeColors.pillSurface, in: RoundedRectangle(cornerRadius: 14))
                                }

                                if !wifiServer.receivedFiles.isEmpty {
                                    Divider()
                                    Text("Inbox 已接收内容")
                                        .font(AnimeFont.cardTitle)
                                        .foregroundColor(AnimeColors.textPrimary)
                                    ForEach(wifiServer.receivedFiles) { file in
                                        HStack(spacing: 10) {
                                            Image(systemName: file.isDirectory ? "folder.fill" : "doc.zipper")
                                                .font(.system(size: 20, weight: .semibold))
                                                .foregroundColor(file.isDirectory ? AnimeColors.skyCyan : AnimeColors.sakuraPink)
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(file.fileName)
                                                    .font(AnimeFont.bodyBold)
                                                    .foregroundColor(AnimeColors.textPrimary)
                                                    .lineLimit(1)
                                                Text(file.isDirectory ? "文件夹 (WebDAV)" : ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))
                                                    .font(AnimeFont.badge)
                                                    .foregroundColor(AnimeColors.textSecondary)
                                            }
                                            Spacer()
                                            Button("导入") {
                                                importInboxItem(file)
                                            }
                                            .buttonStyle(AnimePrimaryButtonStyle())
                                            Button(role: .destructive) {
                                                wifiServer.deleteInboxItem(file)
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.system(size: 16, weight: .semibold))
                                                    .foregroundColor(AnimeColors.amberStar)
                                                    .padding(8)
                                            }
                                        }
                                        .padding(10)
                                        .background(AnimeColors.pillSurface, in: RoundedRectangle(cornerRadius: 12))
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("导入中心")
            .sheet(isPresented: $showFolderPicker) {
                DocumentPickerSheet(contentTypes: [.folder], asCopy: false) { url in
                    importExternalFolderOrFile(url)
                }
            }
            .sheet(isPresented: $showArchivePicker) {
                DocumentPickerSheet(contentTypes: Self.archiveContentTypes, asCopy: false) { url in
                    importArchiveOrHTML(url)
                }
            }
            .alert("导入失败", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .onAppear {
                consumePendingIncomingURLIfPresent()
            }
            .onChange(of: container.pendingIncomingURL) { _ in
                consumePendingIncomingURLIfPresent()
            }
        }
    }

    private func urlRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(AnimeFont.bodyBold)
                .foregroundColor(AnimeColors.textPrimary)
            Spacer()
            Text(value)
                .font(AnimeFont.mono)
                .foregroundColor(AnimeColors.mintEmerald)
                .textSelection(.enabled)
        }
    }

    private func importExternalFolderOrFile(_ url: URL) {
        do {
            let entry = try library.importSecurityScopedURL(url)
            statusBanner = "已挂载「\(entry.title)」(\(entry.effectiveEngine.shortBadge))"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importArchiveOrHTML(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        if ext == "html" || ext == "htm" {
            importExternalFolderOrFile(url)
            return
        }
        importInboxFile(url)
    }

    private func consumePendingIncomingURLIfPresent() {
        guard let url = container.pendingIncomingURL else { return }
        container.pendingIncomingURL = nil
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let ext = url.pathExtension.lowercased()
        if (exists && isDir.boolValue) || ext == "html" || ext == "htm" {
            importExternalFolderOrFile(url)
        } else {
            importInboxFile(url)
        }
    }

    private func importInboxItem(_ item: ReceivedTransferFile) {
        if item.isDirectory {
            do {
                let entry = try library.importSandboxFolder(from: item.fileURL, moveSource: true)
                wifiServer.refreshInboxListing()
                statusBanner = "已导入文件夹「\(entry.title)」(\(entry.effectiveEngine.shortBadge))"
            } catch {
                errorMessage = error.localizedDescription
            }
        } else {
            importInboxFile(item.fileURL)
        }
    }

    private func importInboxFile(_ url: URL) {
        Task {
            do {
                let entry = try await archiveService.importArchive(
                    from: url,
                    library: library,
                    preferredEncoding: archiveEncoding
                )
                statusBanner = "导入成功：「\(entry.title)」(\(entry.effectiveEngine.shortBadge))"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

public struct DocumentPickerSheet: UIViewControllerRepresentable {
    public let contentTypes: [UTType]
    public let asCopy: Bool
    public let onPick: (URL) -> Void

    public init(contentTypes: [UTType], asCopy: Bool, onPick: @escaping (URL) -> Void) {
        self.contentTypes = contentTypes
        self.asCopy = asCopy
        self.onPick = onPick
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    public func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: asCopy)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    public final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }
        public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first {
                onPick(first)
            }
        }
    }
}
