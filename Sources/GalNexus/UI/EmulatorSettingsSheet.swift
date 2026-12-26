import SwiftUI

public struct EmulatorSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var themeManager: AnimeThemeManager
    @Binding public var gestureConfig: GestureConfig
    public let controllerName: String?
    public let keyboardConnected: Bool
    public let onEnterLayoutEdit: (() -> Void)?
    public let onApplyResolutionSoftReset: (() -> Void)?
    public let onSaveAsGlobalDefault: (() -> Void)?

    public init(
        gestureConfig: Binding<GestureConfig>,
        controllerName: String? = nil,
        keyboardConnected: Bool = false,
        onEnterLayoutEdit: (() -> Void)? = nil,
        onApplyResolutionSoftReset: (() -> Void)? = nil,
        onSaveAsGlobalDefault: (() -> Void)? = nil
    ) {
        self._gestureConfig = gestureConfig
        self.controllerName = controllerName
        self.keyboardConnected = keyboardConnected
        self.onEnterLayoutEdit = onEnterLayoutEdit
        self.onApplyResolutionSoftReset = onApplyResolutionSoftReset
        self.onSaveAsGlobalDefault = onSaveAsGlobalDefault
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView()

                Form {
                    Section {
                        Picker("渲染分辨率预设", selection: $gestureConfig.emulatorProfile.resolutionPreset) {
                            ForEach(RenderResolutionPreset.allCases) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .font(AnimeFont.body)

                        if gestureConfig.emulatorProfile.resolutionPreset == .custom {
                            Stepper(
                                "自定义宽度：\(gestureConfig.emulatorProfile.customResolutionWidth) px",
                                value: Binding(
                                    get: { gestureConfig.emulatorProfile.customResolutionWidth },
                                    set: {
                                        gestureConfig.emulatorProfile.customResolutionWidth = Int(
                                            RenderResolutionPreset.clampDimension($0, min: 320, max: 2048)
                                        )
                                    }
                                ),
                                in: 320...2048,
                                step: 32
                            )
                            .font(AnimeFont.subheadline)

                            Stepper(
                                "自定义高度：\(gestureConfig.emulatorProfile.customResolutionHeight) px",
                                value: Binding(
                                    get: { gestureConfig.emulatorProfile.customResolutionHeight },
                                    set: {
                                        gestureConfig.emulatorProfile.customResolutionHeight = Int(
                                            RenderResolutionPreset.clampDimension($0, min: 240, max: 2048)
                                        )
                                    }
                                ),
                                in: 240...2048,
                                step: 32
                            )
                            .font(AnimeFont.subheadline)
                        }

                        if let onApplyResolutionSoftReset {
                            let dims = gestureConfig.emulatorProfile.resolvedViewportDimensions()
                            Button {
                                dismiss()
                                onApplyResolutionSoftReset()
                            } label: {
                                Label("软重启并应用分辨率 (\(dims.width)×\(dims.height))", systemImage: "arrow.triangle.2.circlepath")
                                    .font(AnimeFont.bodyBold)
                                    .foregroundColor(AnimeColors.skyCyan)
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("渲染缩放倍率：\(String(format: "%.2fx", gestureConfig.emulatorProfile.renderScaleFactor))")
                                .font(AnimeFont.subheadline)
                            Slider(value: $gestureConfig.emulatorProfile.renderScaleFactor, in: 0.5...1.5, step: 0.05)
                        }

                        Picker("缩放采样算法", selection: $gestureConfig.emulatorProfile.scalingFilter) {
                            ForEach(DisplayScalingFilter.allCases) { flt in
                                Text(flt.displayName).tag(flt)
                            }
                        }
                        .font(AnimeFont.body)

                        if gestureConfig.emulatorProfile.scalingFilter == .sharpCAS {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("CAS 锐化强度：\(Int(gestureConfig.emulatorProfile.colorAdjustment.sharpness * 100))%")
                                    .font(AnimeFont.subheadline)
                                Slider(value: $gestureConfig.emulatorProfile.colorAdjustment.sharpness, in: 0.0...1.0, step: 0.05)
                            }
                        }

                        Picker("帧率上限", selection: $gestureConfig.emulatorProfile.frameRateCap) {
                            ForEach(FrameRateCap.allCases) { cap in
                                Text(cap.displayName).tag(cap)
                            }
                        }
                        .pickerStyle(.segmented)

                        Toggle("静止帧智能省电（跳过重复 GPU 提交）", isOn: $gestureConfig.emulatorProfile.smartIdlePowerSaver)
                            .font(AnimeFont.body)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("亮度：\(Int(gestureConfig.emulatorProfile.colorAdjustment.brightness * 100))%")
                                .font(AnimeFont.subheadline)
                            Slider(value: $gestureConfig.emulatorProfile.colorAdjustment.brightness, in: -0.35...0.35, step: 0.02)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("对比度：\(Int(gestureConfig.emulatorProfile.colorAdjustment.contrast * 100))%")
                                .font(AnimeFont.subheadline)
                            Slider(value: $gestureConfig.emulatorProfile.colorAdjustment.contrast, in: 0.6...1.5, step: 0.02)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("饱和度：\(Int(gestureConfig.emulatorProfile.colorAdjustment.saturation * 100))%")
                                .font(AnimeFont.subheadline)
                            Slider(value: $gestureConfig.emulatorProfile.colorAdjustment.saturation, in: 0.0...1.8, step: 0.05)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Gamma 曲线：\(String(format: "%.2f", gestureConfig.emulatorProfile.colorAdjustment.gamma))")
                                .font(AnimeFont.subheadline)
                            Slider(value: $gestureConfig.emulatorProfile.colorAdjustment.gamma, in: 0.7...1.5, step: 0.05)
                        }
                        if !gestureConfig.emulatorProfile.colorAdjustment.isNeutral {
                            Button("还原默认色彩与锐化") {
                                gestureConfig.emulatorProfile.colorAdjustment = .neutral
                            }
                            .font(AnimeFont.badge)
                            .foregroundColor(AnimeColors.amberStar)
                        }
                    } header: {
                        Text("自定义分辨率、缩放与画质调色（≤2048px 防爆内存）").font(AnimeFont.badge)
                    }

                    Section {
                        Toggle("静音输出", isOn: $gestureConfig.emulatorProfile.audioConfig.isMuted)
                            .font(AnimeFont.body)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("主音量：\(Int(gestureConfig.emulatorProfile.audioConfig.volume * 100))%")
                                .font(AnimeFont.subheadline)
                            Slider(value: $gestureConfig.emulatorProfile.audioConfig.volume, in: 0.0...1.0, step: 0.05)
                        }
                        Picker("音频缓冲延迟", selection: $gestureConfig.emulatorProfile.audioConfig.latencyPreset) {
                            ForEach(AudioLatencyPreset.allCases) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .font(AnimeFont.body)
                        Toggle("允许与后台音乐/播客混音", isOn: $gestureConfig.emulatorProfile.audioConfig.mixWithOthers)
                            .font(AnimeFont.body)
                    } header: {
                        Text("音频引擎与耳机防断音").font(AnimeFont.badge)
                    }

                    Section {
                        Toggle("游玩期间禁止自动息屏（Auto 自动播放推荐）", isOn: $gestureConfig.emulatorProfile.preventAutoLock)
                            .font(AnimeFont.body)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("夜间超暗压暗蒙版：\(Int(gestureConfig.emulatorProfile.screenDimOverlayOpacity * 100))%")
                                .font(AnimeFont.subheadline)
                            Slider(value: $gestureConfig.emulatorProfile.screenDimOverlayOpacity, in: 0.0...0.75, step: 0.05)
                        }
                        Toggle("屏幕边缘悬浮一键连招宏栏", isOn: $gestureConfig.emulatorProfile.showQuickMacroBar)
                            .font(AnimeFont.body)
                        Toggle("左右手虚拟手柄镜像翻转", isOn: $gestureConfig.emulatorProfile.leftRightHandSwap)
                            .font(AnimeFont.body)
                        if let onSaveAsGlobalDefault {
                            Button {
                                onSaveAsGlobalDefault()
                            } label: {
                                Label("将当前配置保存为全局默认（新游戏自动继承）", systemImage: "bookmark.fill")
                                    .font(AnimeFont.bodyBold)
                                    .foregroundColor(AnimeColors.mintEmerald)
                            }
                        }
                    } header: {
                        Text("护眼阅读、单手镜像与全局预设").font(AnimeFont.badge)
                    }

                    Section {
                        Picker("触控操作模式", selection: $gestureConfig.emulatorProfile.touchControlMode) {
                            ForEach(TouchControlMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        if gestureConfig.emulatorProfile.touchControlMode == .trackpadMouse {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("虚拟鼠标灵敏度：\(String(format: "%.2fx", gestureConfig.emulatorProfile.trackpadSensitivity))")
                                    .font(AnimeFont.subheadline)
                                Slider(value: $gestureConfig.emulatorProfile.trackpadSensitivity, in: 0.5...3.0, step: 0.1)
                            }
                        }

                        Toggle("退出 / 退后台自动保存", isOn: $gestureConfig.emulatorProfile.autoSaveOnExit)
                            .font(AnimeFont.body)

                        Picker("定时自动存档周期", selection: $gestureConfig.emulatorProfile.autoSaveIntervalMinutes) {
                            Text("关闭").tag(0)
                            Text("每 1 分钟").tag(1)
                            Text("每 3 分钟").tag(3)
                            Text("每 5 分钟").tag(5)
                            Text("每 10 分钟").tag(10)
                        }
                        .font(AnimeFont.body)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Hook 对白字号：\(Int(gestureConfig.emulatorProfile.hookFontSize)) pt")
                                .font(AnimeFont.subheadline)
                            Slider(value: $gestureConfig.emulatorProfile.hookFontSize, in: 12...26, step: 1)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Hook 背景不透明度：\(Int(gestureConfig.emulatorProfile.hookOverlayOpacity * 100))%")
                                .font(AnimeFont.subheadline)
                            Slider(value: $gestureConfig.emulatorProfile.hookOverlayOpacity, in: 0.35...1.0, step: 0.05)
                        }
                    } header: {
                        Text("触控鼠标、自动存档与 Hook 外观").font(AnimeFont.badge)
                    }

                    Section {
                        Toggle("显示虚拟手柄 / 摇杆", isOn: $gestureConfig.showVirtualPad)
                            .font(AnimeFont.body)

                        Picker("方向控制模式", selection: $gestureConfig.emulatorProfile.directionalMode) {
                            ForEach(DirectionalInputMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .font(AnimeFont.body)

                        Toggle("显示 L / R 肩键", isOn: $gestureConfig.emulatorProfile.showShoulderButtons)
                            .font(AnimeFont.body)

                        Toggle("触感震动反馈", isOn: $gestureConfig.emulatorProfile.hapticFeedbackEnabled)
                            .font(AnimeFont.body)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("摇杆死区：\(Int(gestureConfig.emulatorProfile.joystickDeadzone * 100))%")
                                .font(AnimeFont.subheadline)
                            Slider(value: $gestureConfig.emulatorProfile.joystickDeadzone, in: 0.08...0.55, step: 0.02)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("按键透明度：\(Int(gestureConfig.emulatorProfile.overlayOpacity * 100))%")
                                .font(AnimeFont.subheadline)
                            Slider(value: $gestureConfig.emulatorProfile.overlayOpacity, in: 0.25...1.0, step: 0.05)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("按键缩放比例：\(String(format: "%.2fx", gestureConfig.emulatorProfile.overlayScale))")
                                .font(AnimeFont.subheadline)
                            Slider(value: $gestureConfig.emulatorProfile.overlayScale, in: 0.75...1.35, step: 0.05)
                        }

                        if let onEnterLayoutEdit {
                            Button {
                                gestureConfig.showVirtualPad = true
                                dismiss()
                                onEnterLayoutEdit()
                            } label: {
                                Label("进入游戏画面自由拖拽排版", systemImage: "hand.draw.fill")
                                    .font(AnimeFont.bodyBold)
                                    .foregroundColor(AnimeColors.sakuraPink)
                            }
                        }
                    } header: {
                        Text("虚拟摇杆与手柄外观").font(AnimeFont.badge)
                    }

                    Section {
                        HStack(spacing: 10) {
                            ForEach(GamepadLayoutPreset.allCases) { preset in
                                Button(preset.displayName) {
                                    gestureConfig.emulatorProfile.applyPreset(preset)
                                }
                                .font(AnimeFont.badge)
                                .buttonStyle(.borderedProminent)
                                .tint(AnimeColors.starlightViolet)
                            }
                        }
                    } header: {
                        Text("一键布局预设").font(AnimeFont.badge)
                    }

                    Section {
                        ForEach(GamepadControlID.allCases) { control in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(control.displayName)
                                        .font(AnimeFont.bodyBold)
                                    Spacer()
                                    Toggle("连发", isOn: turboBinding(for: control))
                                        .labelsHidden()
                                        .tint(AnimeColors.amberStar)
                                    Text("Turbo")
                                        .font(AnimeFont.badge)
                                        .foregroundColor(
                                            gestureConfig.emulatorProfile.turboButtons.contains(control)
                                                ? AnimeColors.amberStar
                                                : AnimeColors.textSecondary
                                        )
                                }

                                Picker(control.displayName, selection: mappingBinding(for: control)) {
                                    ForEach(EmulatorKeyBinding.allCases) { key in
                                        Text(key.displayName).tag(key)
                                    }
                                }
                                .labelsHidden()
                                .font(AnimeFont.body)
                            }
                            .padding(.vertical, 4)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Turbo 连发频率：\(Int(gestureConfig.emulatorProfile.turboRateHz)) Hz")
                                .font(AnimeFont.subheadline)
                            Slider(value: $gestureConfig.emulatorProfile.turboRateHz, in: 6...20, step: 1)
                        }
                    } header: {
                        Text("自定义按键映射与 Turbo 连发").font(AnimeFont.badge)
                    }

                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("运行速度（变速齿轮）")
                                .font(AnimeFont.bodyBold)
                            Picker("运行速度", selection: $gestureConfig.emulatorProfile.emulationSpeed) {
                                ForEach(EmulationSpeedMultiplier.allCases) { spd in
                                    Text(spd.displayLabel).tag(spd)
                                }
                            }
                            .pickerStyle(.segmented)
                        }

                        Picker("画面比例", selection: $gestureConfig.emulatorProfile.aspectRatioMode) {
                            ForEach(DisplayAspectMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .font(AnimeFont.body)

                        Picker("画质滤镜", selection: $gestureConfig.emulatorProfile.visualFilterMode) {
                            ForEach(DisplayVisualFilter.allCases) { flt in
                                Text(flt.displayName).tag(flt)
                            }
                        }
                        .font(AnimeFont.body)

                        Toggle("显示 FPS / 内存性能浮窗", isOn: $gestureConfig.emulatorProfile.showFPSOverlay)
                            .font(AnimeFont.body)
                    } header: {
                        Text("变速齿轮、画面比例与滤镜").font(AnimeFont.badge)
                    }

                    Section {
                        HStack {
                            Label("实体蓝牙手柄", systemImage: "gamecontroller.fill")
                                .font(AnimeFont.body)
                            Spacer()
                            Text(controllerName ?? "未连接（支持 DualSense / Xbox / MFi）")
                                .font(AnimeFont.badge)
                                .foregroundColor(controllerName != nil ? AnimeColors.mintEmerald : AnimeColors.textSecondary)
                        }
                        HStack {
                            Label("实体蓝牙/iPad 键盘", systemImage: "keyboard.fill")
                                .font(AnimeFont.body)
                            Spacer()
                            Text(keyboardConnected ? "已连接（Cmd+S/L/P/K）" : "未连接")
                                .font(AnimeFont.badge)
                                .foregroundColor(keyboardConnected ? AnimeColors.mintEmerald : AnimeColors.textSecondary)
                        }
                        Text("LT = 快存 Slot 0 · RT = 切换 1x/2x 变速 · ABXY / L / R / Start / Select 实时沿用上方按键映射。")
                            .font(AnimeFont.subheadline)
                            .foregroundColor(AnimeColors.textSecondary)
                    } header: {
                        Text("实体手柄支持").font(AnimeFont.badge)
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("模拟与手柄控制")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .font(AnimeFont.bodyBold)
                }
            }
            .preferredColorScheme(themeManager.appearanceMode.colorScheme)
        }
    }

    private func mappingBinding(for control: GamepadControlID) -> Binding<EmulatorKeyBinding> {
        Binding(
            get: { gestureConfig.emulatorProfile.binding(for: control) },
            set: { gestureConfig.emulatorProfile.keyMappings[control] = $0 }
        )
    }

    private func turboBinding(for control: GamepadControlID) -> Binding<Bool> {
        Binding(
            get: { gestureConfig.emulatorProfile.turboButtons.contains(control) },
            set: { enabled in
                if enabled {
                    gestureConfig.emulatorProfile.turboButtons.insert(control)
                } else {
                    gestureConfig.emulatorProfile.turboButtons.remove(control)
                }
            }
        )
    }
}
