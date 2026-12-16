import SwiftUI
import UIKit
import UniformTypeIdentifiers

public struct ImportHubView: View {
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
            List {
                if let statusBanner {
                    Section {
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                            Text(statusBanner)
                                .font(.subheadline)
                            Spacer()
                            Button("查看游戏库") {
                                onImportedGoToLibrary()
                            }
                            .font(.caption.bold())
                        }
                    }
                }

                Section {
                    Button {
                        showFolderPicker = true
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("从「文件」App 原地挂载目录（零拷贝）")
                                    .font(.headline)
                                Text("通过安全作用域书签直接读取外部文件夹，不占用双倍存储空间。")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        } icon: {
                            Image(systemName: "folder.badge.plus")
                                .font(.title2)
                                .foregroundColor(.accentColor)
                        }
                    }

                    Picker("压缩包文件名编码", selection: $archiveEncoding) {
                        ForEach(TextEncodingOption.allCases) { opt in
                            Text(opt.displayName).tag(opt)
                        }
                    }

                    Button {
                        showArchivePicker = true
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("流式解压导入 ZIP / RAR / 7z / APK / XAPK")
                                    .font(.headline)
                                Text("64KB 分块直写磁盘 + APK 套壳自动拆包劫持至原生核心。")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        } icon: {
                            Image(systemName: "doc.zipper")
                                .font(.title2)
                                .foregroundColor(.indigo)
                        }
                    }
                    .disabled(archiveService.isExtracting)

                    if archiveService.isExtracting {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                ProgressView()
                                Text("正在解压：\(archiveService.currentEntryName)")
                                    .font(.caption)
                                    .lineLimit(1)
                                Spacer()
                                Button("取消", role: .destructive) {
                                    archiveService.cancelCurrentExtraction()
                                }
                                .font(.caption.bold())
                            }
                            Text("已解包 \(archiveService.entriesExtracted) 个文件 · \(ByteCountFormatter.string(fromByteCount: Int64(archiveService.bytesWritten), countStyle: .file))")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("本地导入")
                }

                Section {
                    Toggle("启动局域网 Wi-Fi & WebDAV 传包服务", isOn: Binding(
                        get: { wifiServer.isRunning },
                        set: { enabled in
                            if enabled { wifiServer.start() } else { wifiServer.stop() }
                        }
                    ))

                    if wifiServer.isRunning {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("网页上传地址")
                                    .font(.caption.bold())
                                Spacer()
                                Text(wifiServer.serverURLString)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                            HStack {
                                Text("WebDAV 挂载地址")
                                    .font(.caption.bold())
                                Spacer()
                                Text(wifiServer.webDAVURLString)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                            Button("复制网页上传地址") {
                                UIPasteboard.general.string = wifiServer.serverURLString
                            }
                            .font(.caption.bold())
                        }
                    }

                    if !wifiServer.receivedFiles.isEmpty {
                        ForEach(wifiServer.receivedFiles) { file in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(file.fileName)
                                        .font(.subheadline)
                                    Text(ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Button("导入") {
                                    importInboxFile(file.fileURL)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                } header: {
                    Text("Wi-Fi 传包与 WebDAV")
                } footer: {
                    Text("在同一 Wi-Fi 下使用电脑浏览器访问网页上传地址，或在 macOS Finder / Windows 文件管理器挂载 WebDAV 目录传入整文件夹游戏。")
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

    private func importInboxFile(_ url: URL) {
        Task {
            do {
                let entry = try await archiveService.importArchive(
                    from: url,
                    library: library,
                    preferredEncoding: archiveEncoding
                )
                statusBanner = "解压导入成功：「\(entry.title)」(\(entry.effectiveEngine.shortBadge))"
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
