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
            ZStack {
                AnimeBackdropView()

                ScrollView {
                    VStack(spacing: 16) {
                        AnimeGlassCard {
                            VStack(alignment: .leading, spacing: 14) {
                                Label("自定义游戏字体 (.ttf / .otf / .ttc)", systemImage: "textformat")
                                    .font(AnimeFont.sectionTitle)
                                    .foregroundColor(AnimeColors.sakuraPink)

                                Button {
                                    showFontPicker = true
                                } label: {
                                    Label("从「文件」导入字体文件", systemImage: "plus.circle.fill")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(AnimePrimaryButtonStyle())

                                if encodingService.installedFonts.isEmpty {
                                    Text(
                                        encodingService.hasBundledFallbackFont
                                            ? "已内置开源 CJK 回退字体（DroidSansFallback / Apache-2.0），原生核心与 Web 无需导入即可正常显示中日文；导入自定义字体可优先覆盖。"
                                            : "尚未导入自定义字体。当前自动回退 iOS 系统内置 CJK 字体（苹方 / 冬青黑体）。"
                                    )
                                        .font(AnimeFont.body)
                                        .foregroundColor(AnimeColors.textSecondary)
                                } else {
                                    ForEach(encodingService.installedFonts) { font in
                                        HStack {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(font.fileName)
                                                    .font(AnimeFont.bodyBold)
                                                    .foregroundColor(AnimeColors.textPrimary)
                                                Text(ByteCountFormatter.string(fromByteCount: font.fileSizeBytes, countStyle: .file))
                                                    .font(AnimeFont.badge)
                                                    .foregroundColor(AnimeColors.textSecondary)
                                            }
                                            Spacer()
                                            Button(role: .destructive) {
                                                try? encodingService.removeFont(font)
                                            } label: {
                                                Image(systemName: "trash.fill")
                                                    .font(.system(size: 18))
                                                    .padding(8)
                                            }
                                        }
                                        .padding(10)
                                        .background(AnimeColors.pillSurface, in: RoundedRectangle(cornerRadius: 12))
                                    }
                                }
                            }
                        }

                        AnimeGlassCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Label("Windows 字体名映射表", systemImage: "arrow.triangle.2.circlepath")
                                    .font(AnimeFont.sectionTitle)
                                    .foregroundColor(AnimeColors.skyCyan)

                                ForEach(allConfiguredAliases, id: \.self) { alias in
                                    HStack {
                                        Text(alias)
                                            .font(AnimeFont.bodyBold)
                                            .foregroundColor(AnimeColors.textPrimary)
                                        Spacer()
                                        Picker(alias, selection: Binding<String?>(
                                            get: { encodingService.windowsFontMappings[alias] },
                                            set: { target in
                                                encodingService.setMapping(windowsFontName: alias, targetFontFileName: target)
                                            }
                                        )) {
                                            Text("系统默认").tag(String?.none)
                                            ForEach(encodingService.installedFonts) { font in
                                                Text(font.fileName).tag(String?.some(font.fileName))
                                            }
                                        }
                                        .tint(AnimeColors.sakuraPink)
                                    }
                                    Divider()
                                }

                                HStack(spacing: 10) {
                                    TextField("添加字体别名 (如 ＭＳ ゴシック)", text: $newAliasName)
                                        .font(AnimeFont.body)
                                        .padding(10)
                                        .background(AnimeColors.pillSurface, in: RoundedRectangle(cornerRadius: 10))
                                    Button("添加") {
                                        let trimmed = newAliasName.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if !trimmed.isEmpty {
                                            let firstFont = encodingService.installedFonts.first?.fileName
                                            encodingService.setMapping(windowsFontName: trimmed, targetFontFileName: firstFont)
                                            newAliasName = ""
                                        }
                                    }
                                    .buttonStyle(AnimePrimaryButtonStyle())
                                    .disabled(newAliasName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }
                        }

                        AnimeGlassCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("中日文文本编码探测", systemImage: "globe.asia.australia.fill")
                                    .font(AnimeFont.sectionTitle)
                                    .foregroundColor(AnimeColors.mintEmerald)
                                Text("内置 uchardet + 日/中文本规则启发式引擎，支持 Shift-JIS / CP932、GB18030 / GBK、Big5、EUC-JP 与 UTF-8，支持单游戏独立锁定编码。")
                                    .font(AnimeFont.body)
                                    .foregroundColor(AnimeColors.textSecondary)
                            }
                        }
                    }
                    .padding(16)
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
