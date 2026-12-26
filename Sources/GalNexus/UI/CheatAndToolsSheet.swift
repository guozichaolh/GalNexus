import SwiftUI

public struct CheatAndToolsSheet: View {
    public enum Mode {
        case native(
            encodingOverride: TextEncodingOption,
            activeViewportText: String,
            currentFPS: Double,
            availableMemoryMB: UInt64,
            jitText: String,
            onHotSwitchEncoding: (TextEncodingOption) -> Void,
            onPurgeMemory: () -> Void,
            onSoftReset: () -> Void
        )
        case web(
            availableMemoryMB: UInt64,
            jitText: String,
            onEvaluateJS: (String) async -> String,
            onListStorage: () -> [(String, String)],
            onUpdateStorage: (String, String) -> Void,
            onPurgeCache: () -> Void,
            onSoftReset: () -> Void
        )
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var themeManager: AnimeThemeManager
    @Binding public var macros: [EmulatorMacro]
    public let mode: Mode
    public let onExecuteMacro: (EmulatorMacro) -> Void

    @State private var selectedTab: Int = 0
    @State private var selectedEncoding: TextEncodingOption = .auto
    @State private var customJSInput: String = "typeof $gameParty !== 'undefined' ? $gameParty.gold() : 'ready'"
    @State private var jsOutput: String = "等待执行..."
    @State private var storageEntries: [(String, String)] = []
    @State private var editKey: String = ""
    @State private var editValue: String = ""
    @State private var newMacroName: String = ""
    @State private var newMacroSteps: [EmulatorKeyBinding] = [.actionConfirm]
    @State private var newMacroIntervalMs: Double = 90
    @State private var stepDraft: EmulatorKeyBinding = .actionConfirm

    public init(
        macros: Binding<[EmulatorMacro]>,
        mode: Mode,
        onExecuteMacro: @escaping (EmulatorMacro) -> Void
    ) {
        self._macros = macros
        self.mode = mode
        self.onExecuteMacro = onExecuteMacro
        if case let .native(enc, _, _, _, _, _, _, _) = mode {
            self._selectedEncoding = State(initialValue: enc)
        }
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView()

                VStack(spacing: 12) {
                    Picker("工具分页", selection: $selectedTab) {
                        Text(isWebMode ? "金手指与存档变量" : "运行时诊断与优化").tag(0)
                        Text("连招宏指令").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                    if selectedTab == 0 {
                        switch mode {
                        case let .native(_, viewportText, fps, availMB, jitText, onHotEnc, onPurge, onReset):
                            nativeToolsForm(
                                viewportText: viewportText,
                                fps: fps,
                                availableMemoryMB: availMB,
                                jitText: jitText,
                                onHotSwitchEncoding: onHotEnc,
                                onPurgeMemory: onPurge,
                                onSoftReset: onReset
                            )
                        case let .web(availMB, jitText, onEval, onListLS, onUpdateLS, onPurge, onReset):
                            webToolsForm(
                                availableMemoryMB: availMB,
                                jitText: jitText,
                                onEvaluateJS: onEval,
                                onListStorage: onListLS,
                                onUpdateStorage: onUpdateLS,
                                onPurgeCache: onPurge,
                                onSoftReset: onReset
                            )
                        }
                    } else {
                        macrosForm
                    }
                }
            }
            .navigationTitle("模拟器工具箱")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .font(AnimeFont.bodyBold)
                }
            }
            .preferredColorScheme(themeManager.appearanceMode.colorScheme)
            .onAppear {
                if case let .web(_, _, _, onListLS, _, _, _) = mode {
                    storageEntries = onListLS()
                }
            }
        }
    }

    private var isWebMode: Bool {
        if case .web = mode { return true }
        return false
    }

    private func nativeToolsForm(
        viewportText: String,
        fps: Double,
        availableMemoryMB: UInt64,
        jitText: String,
        onHotSwitchEncoding: @escaping (TextEncodingOption) -> Void,
        onPurgeMemory: @escaping () -> Void,
        onSoftReset: @escaping () -> Void
    ) -> some View {
        Form {
            Section {
                diagRow("目标渲染分辨率", value: viewportText)
                diagRow("当前帧率", value: fps > 0 ? String(format: "%.1f FPS", fps) : "待采样")
                diagRow("可用进程内存", value: "\(availableMemoryMB) MB")
                diagRow("设备温度状态", value: thermalLabel())
                diagRow("JIT 运行态", value: jitText)
            } header: {
                Text("实时性能与状态诊断").font(AnimeFont.badge)
            }

            Section {
                Picker("目标文本编码", selection: $selectedEncoding) {
                    ForEach(TextEncodingOption.allCases) { opt in
                        Text(opt.displayName).tag(opt)
                    }
                }
                .font(AnimeFont.body)

                Button {
                    onHotSwitchEncoding(selectedEncoding)
                } label: {
                    Label("立即热切换编码（免重启修复乱码）", systemImage: "character.bubble.fill")
                        .font(AnimeFont.bodyBold)
                        .foregroundColor(AnimeColors.skyCyan)
                }
            } header: {
                Text("实时编码热修复").font(AnimeFont.badge)
            }

            Section {
                Button {
                    onPurgeMemory()
                } label: {
                    Label("一键释放纹理与缓存内存（防 Jetsam）", systemImage: "trash.circle.fill")
                        .font(AnimeFont.bodyBold)
                        .foregroundColor(AnimeColors.mintEmerald)
                }

                Button(role: .destructive) {
                    onSoftReset()
                    dismiss()
                } label: {
                    Label("软重启当前原生核心（应用新分辨率）", systemImage: "arrow.triangle.2.circlepath")
                        .font(AnimeFont.bodyBold)
                }
            } header: {
                Text("内存与核心控制").font(AnimeFont.badge)
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func webToolsForm(
        availableMemoryMB: UInt64,
        jitText: String,
        onEvaluateJS: @escaping (String) async -> String,
        onListStorage: @escaping () -> [(String, String)],
        onUpdateStorage: @escaping (String, String) -> Void,
        onPurgeCache: @escaping () -> Void,
        onSoftReset: @escaping () -> Void
    ) -> some View {
        Form {
            Section {
                diagRow("可用进程内存", value: "\(availableMemoryMB) MB")
                diagRow("设备温度状态", value: thermalLabel())
                diagRow("JIT / 引擎状态", value: jitText)
            } header: {
                Text("Web 运行态").font(AnimeFont.badge)
            }

            Section {
                quickCheatButton("RPG Maker：金币 +99999", icon: "dollarsign.circle.fill") {
                    let res = await onEvaluateJS("typeof $gameParty!=='undefined'?($gameParty.gainGold(99999),'已加金币，当前:'+$gameParty.gold()):'非 RPG Maker MV/MZ 或未进游戏'")
                    jsOutput = res
                }
                quickCheatButton("RPG Maker：全队满血满蓝恢复", icon: "heart.circle.fill") {
                    let res = await onEvaluateJS("typeof $gameParty!=='undefined'?($gameParty.members().forEach(function(m){m.recoverAll();}),'全队已满状态'):'未检测到 $gameParty'")
                    jsOutput = res
                }
                quickCheatButton("RPG Maker：切换穿墙模式", icon: "figure.walk") {
                    let res = await onEvaluateJS("typeof $gamePlayer!=='undefined'?($gamePlayer.setThrough(!$gamePlayer.isThrough()),'穿墙:'+$gamePlayer.isThrough()):'未检测到 $gamePlayer'")
                    jsOutput = res
                }
                quickCheatButton("RPG Maker：切换遇敌开关", icon: "shield.slash.fill") {
                    let res = await onEvaluateJS("typeof $gameSystem!=='undefined'?($gameSystem.isEncounterEnabled()?$gameSystem.disableEncounter():$gameSystem.enableEncounter(),'遇敌开启:'+$gameSystem.isEncounterEnabled()):'未检测到 $gameSystem'")
                    jsOutput = res
                }
            } header: {
                Text("常用快捷金手指（Web / RPG Maker）").font(AnimeFont.badge)
            }

            Section {
                TextEditor(text: $customJSInput)
                    .font(AnimeFont.mono)
                    .frame(minHeight: 74)
                Button {
                    Task {
                        jsOutput = await onEvaluateJS(customJSInput)
                    }
                } label: {
                    Label("执行自定义 JS 脚本", systemImage: "terminal.fill")
                        .font(AnimeFont.bodyBold)
                        .foregroundColor(AnimeColors.sakuraPink)
                }
                Text("结果：\(jsOutput)")
                    .font(AnimeFont.mono)
                    .foregroundColor(AnimeColors.mintEmerald)
            } header: {
                Text("自定义脚本控制台").font(AnimeFont.badge)
            }

            Section {
                Button {
                    storageEntries = onListStorage()
                } label: {
                    Label("刷新 localStorage 键值 (\(storageEntries.count))", systemImage: "arrow.clockwise")
                        .font(AnimeFont.bodyBold)
                }
                TextField("键名 (Key)", text: $editKey)
                    .font(AnimeFont.mono)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("新值 (Value)", text: $editValue)
                    .font(AnimeFont.mono)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("写入并同步沙盒存档") {
                    let k = editKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !k.isEmpty else { return }
                    onUpdateStorage(k, editValue)
                    storageEntries = onListStorage()
                }
                .font(AnimeFont.bodyBold)
                .foregroundColor(AnimeColors.skyCyan)

                ForEach(storageEntries.prefix(20), id: \.0) { pair in
                    Button {
                        editKey = pair.0
                        editValue = pair.1
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pair.0)
                                .font(AnimeFont.badge)
                                .foregroundColor(AnimeColors.sakuraPink)
                            Text(pair.1)
                                .font(AnimeFont.mono)
                                .foregroundColor(AnimeColors.textSecondary)
                                .lineLimit(2)
                        }
                    }
                }
            } header: {
                Text("存档变量编辑器 (localStorage)").font(AnimeFont.badge)
            }

            Section {
                Button {
                    onPurgeCache()
                } label: {
                    Label("清理 WebKit 内存与磁盘缓存", systemImage: "trash.circle.fill")
                        .font(AnimeFont.bodyBold)
                        .foregroundColor(AnimeColors.mintEmerald)
                }
                Button(role: .destructive) {
                    onSoftReset()
                    dismiss()
                } label: {
                    Label("软重启 Web 页面", systemImage: "arrow.triangle.2.circlepath")
                        .font(AnimeFont.bodyBold)
                }
            } header: {
                Text("缓存与重启").font(AnimeFont.badge)
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var macrosForm: some View {
        Form {
            Section {
                ForEach(macros) { macro in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(macro.name)
                                .font(AnimeFont.bodyBold)
                                .foregroundColor(AnimeColors.textPrimary)
                            Text("\(macro.steps.map(\.shortLabel).joined(separator: " → ")) · \(macro.stepIntervalMs)ms")
                                .font(AnimeFont.badge)
                                .foregroundColor(AnimeColors.textSecondary)
                        }
                        Spacer()
                        Button("执行") {
                            onExecuteMacro(macro)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AnimeColors.sakuraPink)
                        .font(AnimeFont.badge)
                    }
                }
                .onDelete { offsets in
                    macros.remove(atOffsets: offsets)
                }
            } header: {
                Text("已保存连招宏").font(AnimeFont.badge)
            }

            Section {
                TextField("宏名称（如：一键快存截图）", text: $newMacroName)
                    .font(AnimeFont.body)

                HStack {
                    Picker("追加步骤", selection: $stepDraft) {
                        ForEach(EmulatorKeyBinding.allCases) { b in
                            Text(b.displayName).tag(b)
                        }
                    }
                    .font(AnimeFont.body)
                    Button("添加") {
                        if newMacroSteps.count < 6 {
                            newMacroSteps.append(stepDraft)
                        }
                    }
                    .font(AnimeFont.bodyBold)
                    .foregroundColor(AnimeColors.skyCyan)
                }

                Text("步骤：\(newMacroSteps.map(\.shortLabel).joined(separator: " → "))")
                    .font(AnimeFont.badge)
                    .foregroundColor(AnimeColors.mintEmerald)

                VStack(alignment: .leading, spacing: 6) {
                    Text("步骤间隔：\(Int(newMacroIntervalMs)) ms")
                        .font(AnimeFont.subheadline)
                    Slider(value: $newMacroIntervalMs, in: 30...500, step: 10)
                }

                HStack {
                    Button("清空步骤") {
                        newMacroSteps = []
                    }
                    .foregroundColor(AnimeColors.amberStar)
                    Spacer()
                    Button("保存新宏") {
                        let name = newMacroName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty, !newMacroSteps.isEmpty else { return }
                        macros.append(EmulatorMacro(name: name, steps: newMacroSteps, stepIntervalMs: Int(newMacroIntervalMs)))
                        newMacroName = ""
                        newMacroSteps = [.actionConfirm]
                    }
                    .font(AnimeFont.bodyBold)
                    .foregroundColor(AnimeColors.sakuraPink)
                }
            } header: {
                Text("创建自定义多步宏").font(AnimeFont.badge)
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func quickCheatButton(_ title: String, icon: String, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            Label(title, systemImage: icon)
                .font(AnimeFont.bodyBold)
                .foregroundColor(AnimeColors.sakuraPink)
        }
    }

    private func diagRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(AnimeFont.body)
            Spacer()
            Text(value)
                .font(AnimeFont.badge)
                .foregroundColor(AnimeColors.skyCyan)
        }
    }

    private func thermalLabel() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "正常"
        case .fair: return "微温"
        case .serious: return "较热（建议降分辨率/30FPS）"
        case .critical: return "过热（已建议省电）"
        @unknown default: return "未知"
        }
    }
}
