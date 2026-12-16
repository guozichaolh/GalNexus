import SwiftUI

public struct GameDetailConfigSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: GameLibraryStore
    @EnvironmentObject private var encodingService: EncodingService

    public let gameID: UUID

    public init(gameID: UUID) {
        self.gameID = gameID
    }

    private var gameIndex: Int? {
        library.games.firstIndex(where: { $0.id == gameID })
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView()

                if let idx = gameIndex {
                    let game = library.games[idx]
                    Form {
                        Section {
                            TextField("游戏标题", text: binding(for: \.title))
                                .font(AnimeFont.bodyBold)
                            HStack {
                                Text("自动嗅探结果")
                                    .font(AnimeFont.body)
                                Spacer()
                                Text("\(game.detectedEngine.displayName) (\(Int(game.detectionConfidence * 100))%)")
                                    .font(AnimeFont.badge)
                                    .foregroundColor(AnimeColors.skyCyan)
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
                            Picker("指定运行引擎", selection: Binding<EngineType?>(
                                get: { library.games[idx].manualEngineOverride },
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
                            Picker("文本编码锁定", selection: binding(for: \.encodingOverride)) {
                                ForEach(TextEncodingOption.allCases) { opt in
                                    Text(opt.displayName).tag(opt)
                                }
                            }
                            .font(AnimeFont.body)

                            Picker("专属替换字体", selection: Binding<String?>(
                                get: { library.games[idx].customFontFileName },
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
                            Picker("单游戏 JIT 策略", selection: binding(for: \.jitOverride)) {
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

                        Section {
                            Toggle("显示虚拟方向键 (RPG 推荐)", isOn: binding(for: \.gestureProfile.showVirtualPad))
                                .font(AnimeFont.body)
                            Toggle("适配安全区（避开刘海/灵动岛）", isOn: binding(for: \.gestureProfile.respectSafeArea))
                                .font(AnimeFont.body)
                            Picker("屏幕方向锁定", selection: binding(for: \.gestureProfile.orientationLock)) {
                                ForEach(ScreenOrientationLock.allCases) { lock in
                                    Text(lock.displayName).tag(lock)
                                }
                            }
                            .font(AnimeFont.body)
                            Picker("双指轻点", selection: binding(for: \.gestureProfile.twoFingerTap)) {
                                ForEach(GalTouchAction.allCases) { act in
                                    Text(act.displayName).tag(act)
                                }
                            }
                            .font(AnimeFont.body)
                            Picker("双指下滑", selection: binding(for: \.gestureProfile.twoFingerSwipeDown)) {
                                ForEach(GalTouchAction.allCases) { act in
                                    Text(act.displayName).tag(act)
                                }
                            }
                            .font(AnimeFont.body)
                            Picker("长按手势", selection: binding(for: \.gestureProfile.longPress)) {
                                ForEach(GalTouchAction.allCases) { act in
                                    Text(act.displayName).tag(act)
                                }
                            }
                            .font(AnimeFont.body)
                            Picker("三指轻点", selection: binding(for: \.gestureProfile.threeFingerTap)) {
                                ForEach(GalTouchAction.allCases) { act in
                                    Text(act.displayName).tag(act)
                                }
                            }
                            .font(AnimeFont.body)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("长按触发时长: \(String(format: "%.2f", game.gestureProfile.longPressDurationSec)) 秒")
                                    .font(AnimeFont.subheadline)
                                Slider(value: binding(for: \.gestureProfile.longPressDurationSec), in: 0.2...1.2, step: 0.05)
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
            .preferredColorScheme(.dark)
        }
    }

    private func binding<Value>(for keyPath: WritableKeyPath<GameEntry, Value>) -> Binding<Value> {
        Binding(
            get: {
                library.games.first(where: { $0.id == gameID })![keyPath: keyPath]
            },
            set: { newValue in
                library.updateGame(id: gameID) { item in
                    item[keyPath: keyPath] = newValue
                }
            }
        )
    }
}
