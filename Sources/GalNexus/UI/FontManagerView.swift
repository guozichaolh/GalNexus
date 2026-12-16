import CoreText
import SwiftUI
import UniformTypeIdentifiers

public struct FontManagerView: View {
    @EnvironmentObject private var encodingService: EncodingService

    @State private var showFontPicker = false
    @State private var newAliasName: String = ""
    @State private var errorMessage: String?

    public init() {}

    private static var fontContentTypes: [UTType] {
        var types: [UTType] = [.font]
        if let ttf = UTType(filenameExtension: "ttf") { types.append(ttf) }
        if let otf = UTType(filenameExtension: "otf") { types.append(otf) }
        if let ttc = UTType(filenameExtension: "ttc") { types.append(ttc) }
        return types
    }

    public var body: some View {
        NavigationStack {
            List {
                Section("导入自定义字体 (.ttf / .otf / .ttc)") {
                    Button {
                        showFontPicker = true
                    } label: {
                        Label("从「文件」导入字体文件", systemImage: "plus.circle")
                    }

                    if encodingService.installedFonts.isEmpty {
                        Text("尚未导入自定义字体。当前使用 iOS 系统内置 CJK 字体回退。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(encodingService.installedFonts) { font in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(font.fileName)
                                        .font(.subheadline)
                                    Text(ByteCountFormatter.string(fromByteCount: font.fileSizeBytes, countStyle: .file))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    try? encodingService.removeFont(font)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                Section("Windows 常见游戏字体映射表") {
                    ForEach(allConfiguredAliases, id: \.self) { alias in
                        Picker(alias, selection: Binding<String?>(
                            get: { encodingService.windowsFontMappings[alias] },
                            set: { target in
                                encodingService.setMapping(windowsFontName: alias, targetFontFileName: target)
                            }
                        )) {
                            Text("默认回退").tag(String?.none)
                            ForEach(encodingService.installedFonts) { font in
                                Text(font.fileName).tag(String?.some(font.fileName))
                            }
                        }
                    }

                    HStack {
                        TextField("添加自定义字体名 (如 ＭＳ ゴシック)", text: $newAliasName)
                        Button("添加") {
                            let trimmed = newAliasName.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                let firstFont = encodingService.installedFonts.first?.fileName
                                encodingService.setMapping(windowsFontName: trimmed, targetFontFileName: firstFont)
                                newAliasName = ""
                            }
                        }
                        .disabled(newAliasName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section("中日文文本编码探测引擎") {
                    Text("已集成 uchardet + 日/中文双字节启发式探测（支持 Shift-JIS / CP932、GB18030 / GBK、Big5、EUC-JP、UTF-8），可在每个游戏的详细设置中单独锁定编码。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("字体与编码")
            .sheet(isPresented: $showFontPicker) {
                DocumentPickerSheet(contentTypes: Self.fontContentTypes, asCopy: false) { url in
                    do {
                        let imported = try encodingService.importFont(from: url)
                        CTFontManagerRegisterFontsForURL(imported.fileURL as CFURL, .process, nil)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .alert("字体操作失败", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private var allConfiguredAliases: [String] {
        var merged = EncodingService.defaultWindowsFontAliases
        for k in encodingService.windowsFontMappings.keys.sorted() where !merged.contains(k) {
            merged.append(k)
        }
        return merged
    }
}
