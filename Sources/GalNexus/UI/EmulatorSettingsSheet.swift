import SwiftUI

public struct EmulatorSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding public var gestureConfig: GestureConfig
    public let controllerName: String?
    public let onEnterLayoutEdit: (() -> Void)?

    public init(
        gestureConfig: Binding<GestureConfig>,
        controllerName: String? = nil,
        onEnterLayoutEdit: (() -> Void)? = nil
    ) {
        self._gestureConfig = gestureConfig
        self.controllerName = controllerName
        self.onEnterLayoutEdit = onEnterLayoutEdit
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AnimeBackdropView()

                Form {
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
            .preferredColorScheme(.dark)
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
