import SwiftUI
import UniformTypeIdentifiers

private enum XP3RuleModeChoice: String, CaseIterable, Identifiable {
    case none = "none"
    case xor = "xor"
    case hashByte = "hash_byte"
    case sub = "sub"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "未启用外部密钥规则"
        case .xor: return "常量 XOR 解密 (xor)"
        case .hashByte: return "文件哈希 XOR (hash_byte)"
        case .sub: return "字节减法偏移 (sub)"
        }
    }
}

public struct GameDetailConfigSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var themeManager: AnimeThemeManager
    @EnvironmentObject private var library: GameLibraryStore
    @EnvironmentObject private var encodingService: EncodingService

    public let gameID: UUID

    @State private var showWasmImporter = false
    @State private var showCoverImporter = false
    @State private var showEmulatorSettings = false
    @State private var coverStatusMessage: String?
    @State private var globalProfileStatus: String?
    @State private var tagsDraft: String = ""
    @State private var xp3WasmPresent = false
    @State private var xp3RuleMode: XP3RuleModeChoice = .none
    @State private var xp3KeyHex: String = "0x00"
    @State private var xp3StatusMessage: String?

    public init(gameID: UUID) {
        self.gameID = gameID
    }

    private var gameIndex: Int? {
        library.games.firstIndex(where: { $0.id == gameID })
    }

    private var gameSaveDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("GalNexusSaves/\(gameID.uuidString)", isDirectory: true)
    }

    private var xp3WasmURL: URL {
        gameSaveDirectory.appendingPathComponent("xp3filter.wasm")
    }

    private var xp3JsonURL: URL {
        gameSaveDirectory.appendingPathComponent("xp3filter.json")
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView()

                if let idx = gameIndex {
                    let game = library.games[idx]
                    Form {
                        Section {
                            TextField("游戏标题", text: binding(for: \.title, fallback: game.title))
                                .font(AnimeFont.bodyBold)
                            HStack {
                                Text("自动嗅探结果")
                                    .font(AnimeFont.body)
                                Spacer()
                                Text("\(game.detectedEngine.displayName) (\(Int(game.detectionConfidence * 100))%)")
                                    .font(AnimeFont.badge)
                                    .foregroundColor(AnimeColors.skyCyan)
                            }
                            Toggle("收藏这部作品", isOn: binding(for: \.isFavorite, fallback: game.isFavorite))
                                .font(AnimeFont.body)
                                .tint(AnimeColors.amberStar)
                            HStack {
                                Text("累计游玩时长")
                                    .font(AnimeFont.body)
                                Spacer()
                                Text(game.formattedPlayTime)
                                    .font(AnimeFont.badge)
                                    .foregroundColor(AnimeColors.mintEmerald)
                            }
                            if !game.detectionEvidence.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("嗅探依据")
                                        .font(AnimeFont.bodyBold)
                                        .foregroundColor(AnimeColors.textPrimary)
                                    ForEach(game.detectionEvidence, id: \.self) { ev in
                                        Text("• \(ev)")
                                            .font(AnimeFont.subheadline)
                                            .foregroundColor(AnimeColors.textSecondary)
                                    }
                                }
                            }
                        } header: {
                            Text("基本信息").font(AnimeFont.badge)
                        }

                        Section {
                            HStack(spacing: 12) {
                                Button("从「文件」选择封面图") {
                                    showCoverImporter = true
                                }
                                .font(AnimeFont.bodyBold)
                                .foregroundColor(AnimeColors.sakuraPink)

                                Spacer()

                                if game.customCoverFileName != nil {
                                    Button("恢复默认") {
                                        library.clearCustomCover(for: gameID)
                                        coverStatusMessage = "已恢复默认封面"
                                    }
                                    .font(AnimeFont.badge)
                                    .foregroundColor(AnimeColors.amberStar)
                                }
                            }
                            Button("使用最新截图设为封面") {
                                applyLatestScreenshotAsCover()
                            }
                            .font(AnimeFont.bodyBold)
                            .foregroundColor(AnimeColors.skyCyan)

                            if let coverStatusMessage {
                                Text(coverStatusMessage)
                                    .font(AnimeFont.badge)
                                    .foregroundColor(AnimeColors.mintEmerald)
                            }

                            TextField("自定义标签（逗号分隔，如：纯爱,校园,神作）", text: $tagsDraft)
                                .font(AnimeFont.body)
                                .onSubmit {
                                    saveTagsDraft()
                                }
                            Button("保存标签") {
                                saveTagsDraft()
                            }
                            .font(AnimeFont.badge)
                            .foregroundColor(AnimeColors.skyCyan)

                            VStack(alignment: .leading, spacing: 6) {
                                Text("攻略 / 路线笔记")
                                    .font(AnimeFont.subheadline)
                                    .foregroundColor(AnimeColors.textSecondary)
                                TextEditor(text: binding(for: \.userNotes, fallback: game.userNotes))
                                    .font(AnimeFont.body)
                                    .frame(minHeight: 88)
                            }
                        } header: {
                            Text("封面、标签与攻略笔记").font(AnimeFont.badge)
                        }

                        Section {
                            Picker("指定运行引擎", selection: Binding<EngineType?>(
                                get: { library.games.first(where: { $0.id == gameID })?.manualEngineOverride },
                                set: { newVal in
                                    library.updateGame(id: gameID) { $0.manualEngineOverride = newVal }
                                }
                            )) {
                                Text("自动识别 (\(game.detectedEngine.shortBadge))").tag(EngineType?.none)
                                ForEach(EngineType.allCases.filter { $0 != .unknown }) { eng in
                                    Text("[\(eng.camp.rawValue)] \(eng.displayName)").tag(EngineType?.some(eng))
                                }
                            }
                            .font(AnimeFont.body)
                        } header: {
                            Text("引擎核心覆写").font(AnimeFont.badge)
                        }

                        Section {
                            Picker("文本编码锁定", selection: binding(for: \.encodingOverride, fallback: game.encodingOverride)) {
                                ForEach(TextEncodingOption.allCases) { opt in
                                    Text(opt.displayName).tag(opt)
                                }
                            }
                            .font(AnimeFont.body)

                            Picker("专属替换字体", selection: Binding<String?>(
                                get: { library.games.first(where: { $0.id == gameID })?.customFontFileName },
                                set: { newVal in
                                    library.updateGame(id: gameID) { $0.customFontFileName = newVal }
                                }
                            )) {
                                Text("使用系统 / 全局字体映射").tag(String?.none)
                                ForEach(encodingService.installedFonts) { font in
                                    Text(font.fileName).tag(String?.some(font.fileName))
                                }
                            }
                            .font(AnimeFont.body)
                        } header: {
                            Text("编码与自定义字体").font(AnimeFont.badge)
                        }

                        Section {
                            Picker("单游戏 JIT 策略", selection: binding(for: \.jitOverride, fallback: game.jitOverride)) {
                                ForEach(GameJITOverride.allCases) { mode in
                                    Text(mode.displayName).tag(mode)
                                }
                            }
                            .font(AnimeFont.body)
                            Text(game.effectiveEngine.jitRoleDescription)
                                .font(AnimeFont.subheadline)
                                .foregroundColor(AnimeColors.textSecondary)
                        } header: {
                            Text("JIT 策略覆写").font(AnimeFont.badge)
                        }

                        if game.effectiveEngine == .kirikiri2 || game.effectiveEngine == .kirikiriZ {
                            Section {
                                HStack {
                                    Text("WAMR .wasm 解密插件")
                                        .font(AnimeFont.body)
                                    Spacer()
                                    Text(xp3WasmPresent ? "已挂载 xp3filter.wasm" : "未挂载")
                                        .font(AnimeFont.badge)
                                        .foregroundColor(xp3WasmPresent ? AnimeColors.mintEmerald : AnimeColors.textSecondary)
                                }

                                HStack(spacing: 12) {
                                    Button("导入 .wasm 插件") {
                                        showWasmImporter = true
                                    }
                                    .font(AnimeFont.bodyBold)
                                    .foregroundColor(AnimeColors.sakuraPink)

                                    if xp3WasmPresent {
                                        Spacer()
                                        Button("移除插件") {
                                            removeXP3Wasm()
                                        }
                                        .font(AnimeFont.bodyBold)
                                        .foregroundColor(AnimeColors.amberStar)
                                    }
                                }

                                Picker("XP3 外部密钥规则", selection: $xp3RuleMode) {
                                    ForEach(XP3RuleModeChoice.allCases) { mode in
                                        Text(mode.displayName).tag(mode)
                                    }
                                }
                                .font(AnimeFont.body)

                                if xp3RuleMode != .none {
                                    HStack {
                                        Text("密钥十六进制 (Hex)")
                                            .font(AnimeFont.body)
                                        Spacer()
                                        TextField("0x00", text: $xp3KeyHex)
                                            .font(AnimeFont.mono)
                                            .multilineTextAlignment(.trailing)
                                            .autocorrectionDisabled()
                                            .textInputAutocapitalization(.never)
                                            .frame(maxWidth: 140)
                                    }
                                }

                                Button("保存 XP3 解密配置") {
                                    saveXP3RuleConfig()
                                }
                                .font(AnimeFont.bodyBold)
                                .foregroundColor(AnimeColors.skyCyan)

                                if let msg = xp3StatusMessage {
                                    Text(msg)
                                        .font(AnimeFont.subheadline)
                                        .foregroundColor(AnimeColors.mintEmerald)
                                }
                            } header: {
                                Text("XP3 解密插件 (WAMR / 密钥)").font(AnimeFont.badge)
                            }
                        }

                        if game.effectiveEngine == .renpy {
                            Section {
                                Toggle("Ren'Py 6/7 (Python 2 → 3) 强制兼容转译", isOn: Binding<Bool>(
                                    get: { library.games.first(where: { $0.id == gameID })?.renpyForcePy2Compat ?? false },
                                    set: { newVal in
                                        library.updateGame(id: gameID) { $0.renpyForcePy2Compat = newVal }
                                    }
                                ))
                                .font(AnimeFont.body)

                                HStack {
                                    Text("Python 运行时")
                                        .font(AnimeFont.body)
                                    Spacer()
                                    Text("CPython 3.12.8 嵌入式")
                                        .font(AnimeFont.badge)
                                        .foregroundColor(AnimeColors.skyCyan)
                                }

                                Text("默认自动侦测旧版 Ren'Py 6/7 Python 2 语法并生成只读零拷贝兼容覆写层；在 4GB 设备上自动锁定 CG 缓存上限 (≤220MB) 并支持内存压力即刻回收。")
                                    .font(AnimeFont.subheadline)
                                    .foregroundColor(AnimeColors.textSecondary)
                            } header: {
                                Text("Ren'Py 8 运行时与 Py2 兼容").font(AnimeFont.badge)
                            }
                        }

                        Section {
                            Button {
                                showEmulatorSettings = true
                            } label: {
                                Label("打开完整摇杆、按键映射与滤镜控制台", systemImage: "gamecontroller.fill")
                                    .font(AnimeFont.bodyBold)
                                    .foregroundColor(AnimeColors.sakuraPink)
                            }
                            HStack(spacing: 12) {
                                Button("设为全局默认配置") {
                                    library.saveGlobalDefaultEmulatorProfile(game.gestureProfile.emulatorProfile)
                                    globalProfileStatus = "已保存为全局默认配置（新游戏自动继承）"
                                }
                                .font(AnimeFont.badge)
                                .foregroundColor(AnimeColors.mintEmerald)
                                Spacer()
                                Button("载入全局默认") {
                                    if let def = library.loadGlobalDefaultEmulatorProfile() {
                                        library.updateGame(id: gameID) { $0.gestureProfile.emulatorProfile = def }
                                        globalProfileStatus = "已载入全局默认模拟器配置"
                                    } else {
                                        globalProfileStatus = "尚未保存全局默认配置"
                                    }
                                }
                                .font(AnimeFont.badge)
                                .foregroundColor(AnimeColors.skyCyan)
                            }
                            if let globalProfileStatus {
                                Text(globalProfileStatus)
                                    .font(AnimeFont.badge)
                                    .foregroundColor(AnimeColors.textSecondary)
                            }
                            Toggle("显示虚拟摇杆 / 手柄 (RPG 推荐)", isOn: binding(for: \.gestureProfile.showVirtualPad, fallback: game.gestureProfile.showVirtualPad))
                                .font(AnimeFont.body)
                            Toggle("适配安全区（避开刘海/灵动岛）", isOn: binding(for: \.gestureProfile.respectSafeArea, fallback: game.gestureProfile.respectSafeArea))
                                .font(AnimeFont.body)
                            Picker("屏幕方向锁定", selection: binding(for: \.gestureProfile.orientationLock, fallback: game.gestureProfile.orientationLock)) {
                                ForEach(ScreenOrientationLock.allCases) { lock in
                                    Text(lock.displayName).tag(lock)
                                }
                            }
                            .font(AnimeFont.body)
                            Picker("双指轻点", selection: binding(for: \.gestureProfile.twoFingerTap, fallback: game.gestureProfile.twoFingerTap)) {
                                ForEach(GalTouchAction.allCases) { act in
                                    Text(act.displayName).tag(act)
                                }
                            }
                            .font(AnimeFont.body)
                            Picker("双指下滑", selection: binding(for: \.gestureProfile.twoFingerSwipeDown, fallback: game.gestureProfile.twoFingerSwipeDown)) {
                                ForEach(GalTouchAction.allCases) { act in
                                    Text(act.displayName).tag(act)
                                }
                            }
                            .font(AnimeFont.body)
                            Picker("长按手势", selection: binding(for: \.gestureProfile.longPress, fallback: game.gestureProfile.longPress)) {
                                ForEach(GalTouchAction.allCases) { act in
                                    Text(act.displayName).tag(act)
                                }
                            }
                            .font(AnimeFont.body)
                            Picker("三指轻点", selection: binding(for: \.gestureProfile.threeFingerTap, fallback: game.gestureProfile.threeFingerTap)) {
                                ForEach(GalTouchAction.allCases) { act in
                                    Text(act.displayName).tag(act)
                                }
                            }
                            .font(AnimeFont.body)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("长按触发时长: \(String(format: "%.2f", game.gestureProfile.longPressDurationSec)) 秒")
                                    .font(AnimeFont.subheadline)
                                Slider(value: binding(for: \.gestureProfile.longPressDurationSec, fallback: game.gestureProfile.longPressDurationSec), in: 0.2...1.2, step: 0.05)
                            }
                        } header: {
                            Text("触控手势与屏幕设置").font(AnimeFont.badge)
                        }
                    }
                    .scrollContentBackground(.hidden)
                } else {
                    Text("未找到该游戏条目")
                        .font(AnimeFont.body)
                }
            }
            .navigationTitle("游戏详细设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .font(AnimeFont.bodyBold)
                }
            }
            .onAppear {
                loadXP3Config()
                if let g = library.games.first(where: { $0.id == gameID }) {
                    tagsDraft = g.tags.joined(separator: ", ")
                }
            }
            .fileImporter(
                isPresented: $showCoverImporter,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { res in
                if case let .success(urls) = res, let picked = urls.first {
                    let ok = library.setCustomCover(for: gameID, fromImageURL: picked)
                    coverStatusMessage = ok ? "已更新自定义封面" : "读取图片失败"
                }
            }
            .fileImporter(
                isPresented: $showWasmImporter,
                allowedContentTypes: [UTType(filenameExtension: "wasm") ?? .data, .data],
                allowsMultipleSelection: false
            ) { res in
                if case let .success(urls) = res, let picked = urls.first {
                    importXP3Wasm(from: picked)
                }
            }
            .sheet(isPresented: $showEmulatorSettings) {
                EmulatorSettingsSheet(
                    gestureConfig: binding(for: \.gestureProfile, fallback: GestureConfig.defaultConfig(for: library.games.first(where: { $0.id == gameID })?.effectiveEngine ?? .unknown))
                )
            }
            .preferredColorScheme(themeManager.appearanceMode.colorScheme)
        }
    }

    private func saveTagsDraft() {
        let parsed = tagsDraft
            .replacingOccurrences(of: "，", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        library.updateGame(id: gameID) { $0.tags = parsed }
        tagsDraft = parsed.joined(separator: ", ")
        coverStatusMessage = "已保存 \(parsed.count) 个标签"
    }

    private func applyLatestScreenshotAsCover() {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let dir = docs.appendingPathComponent("Screenshots", isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            coverStatusMessage = "截图相册为空"
            return
        }
        let latest = files
            .filter { $0.pathExtension.lowercased() == "png" || $0.pathExtension.lowercased() == "jpg" }
            .sorted {
                let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d0 > d1
            }
            .first
        guard let latest else {
            coverStatusMessage = "截图相册为空"
            return
        }
        let ok = library.setCustomCover(for: gameID, fromImageURL: latest)
        coverStatusMessage = ok ? "已将最新截图设为封面" : "设置封面失败"
    }

    private func loadXP3Config() {
        let fm = FileManager.default
        xp3WasmPresent = fm.fileExists(atPath: xp3WasmURL.path)
        if let data = try? Data(contentsOf: xp3JsonURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let modeStr = obj["mode"] as? String,
               let parsed = XP3RuleModeChoice(rawValue: modeStr.lowercased()) {
                xp3RuleMode = parsed
            } else {
                xp3RuleMode = .none
            }
            if let keyNum = obj["key"] as? NSNumber {
                xp3KeyHex = String(format: "0x%X", keyNum.uint32Value)
            } else if let keyStr = obj["key"] as? String, !keyStr.isEmpty {
                xp3KeyHex = keyStr
            }
        }
    }

    private func importXP3Wasm(from srcURL: URL) {
        let accessed = srcURL.startAccessingSecurityScopedResource()
        defer { if accessed { srcURL.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: gameSaveDirectory, withIntermediateDirectories: true)
            if fm.fileExists(atPath: xp3WasmURL.path) {
                try fm.removeItem(at: xp3WasmURL)
            }
            try fm.copyItem(at: srcURL, to: xp3WasmURL)
            xp3WasmPresent = true
            xp3StatusMessage = "已导入 \(srcURL.lastPathComponent) 至存档目录"
        } catch {
            xp3StatusMessage = "导入失败: \(error.localizedDescription)"
        }
    }

    private func removeXP3Wasm() {
        try? FileManager.default.removeItem(at: xp3WasmURL)
        xp3WasmPresent = false
        xp3StatusMessage = "已移除 xp3filter.wasm"
    }

    private func saveXP3RuleConfig() {
        let fm = FileManager.default
        if xp3RuleMode == .none {
            try? fm.removeItem(at: xp3JsonURL)
            xp3StatusMessage = "已清除外部密钥规则"
            return
        }
        let cleaned = xp3KeyHex.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = cleaned.hasPrefix("0x") || cleaned.hasPrefix("0X") ? String(cleaned.dropFirst(2)) : cleaned
        let parsedKey = UInt32(stripped, radix: 16) ?? UInt32(cleaned) ?? 0
        let payload: [String: Any] = [
            "mode": xp3RuleMode.rawValue,
            "key": parsedKey
        ]
        do {
            try fm.createDirectory(at: gameSaveDirectory, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted])
            try data.write(to: xp3JsonURL, options: .atomic)
            xp3StatusMessage = "已保存规则 (\(xp3RuleMode.rawValue), key=0x\(String(parsedKey, radix: 16).uppercased()))"
        } catch {
            xp3StatusMessage = "保存失败: \(error.localizedDescription)"
        }
    }

    private func binding<Value>(for keyPath: WritableKeyPath<GameEntry, Value>, fallback: Value) -> Binding<Value> {
        Binding(
            get: {
                library.games.first(where: { $0.id == gameID })?[keyPath: keyPath] ?? fallback
            },
            set: { newValue in
                library.updateGame(id: gameID) { item in
                    item[keyPath: keyPath] = newValue
                }
            }
        )
    }
}
