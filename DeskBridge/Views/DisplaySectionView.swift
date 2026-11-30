import SwiftUI

struct DisplaySectionView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let theme = state.resolvedTheme

        VStack(alignment: .leading, spacing: 14) {
            if state.displays.count > 1 {
                displaySelectorRow(theme: theme)
            }

            DeskBridgeGlassContainer(theme: theme, spacing: 4) {
                VStack(alignment: .leading, spacing: 14) {
                    if let msg = state.displayMessage {
                        DeskBridgeCard(theme: theme) {
                            Label(msg, systemImage: "info.circle")
                                .foregroundStyle(.orange)
                        }
                    }

                    if state.displays.isEmpty {
                        DeskBridgeCard(theme: theme) {
                            Text("未检测到在线显示器")
                                .foregroundStyle(.secondary)
                        }
                    } else if let display = state.selectedDisplay {
                        displaySpecCard(display: display, theme: theme)
                        brightnessAndRefreshCard(display: display, theme: theme)
                        hiDPICard(display: display, theme: theme)
                        colorControlCard(display: display, theme: theme)
                    }
                }
            }
        }
    }

    private func displaySelectorRow(theme: ResolvedTheme) -> some View {
        HStack(spacing: 12) {
            ForEach(state.displays) { item in
                let isSelected = item.id == state.selectedDisplay?.id
                DeskBridgeActionButton(
                    "\(item.name)（\(item.isBuiltIn ? "内屏" : "外接") · \(item.arrangementRole.title)）",
                    systemImage: item.isBuiltIn ? "laptopcomputer" : "display",
                    theme: theme,
                    role: isSelected ? .primary : .secondary
                ) {
                    state.selectDisplay(item.id)
                }
            }
            Spacer()
        }
    }

    private func displaySpecCard(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(display.name, systemImage: display.isBuiltIn ? "laptopcomputer" : "display")
                        .font(.headline)
                    Spacer()
                    DeskBridgeStatusBadge(
                        text: display.roleBadgeTitle,
                        tint: display.arrangementRole == .mirrored ? .purple : (display.isBuiltIn ? .indigo : .blue),
                        theme: theme
                    )
                    DeskBridgeStatusBadge(
                        text: display.virtualHiDPIActive ? "虚拟屏 HiDPI" : (display.isCurrentlyHiDPI ? "原生 HiDPI" : "LoDPI"),
                        tint: display.isCurrentlyHiDPI ? .teal : .orange,
                        theme: theme
                    )
                }

                HStack(spacing: 20) {
                    LabeledContent("屏幕类型", value: "\(display.hardwareTypeLabel)（\(display.arrangementRole.title)）")
                    LabeledContent("物理分辨率", value: display.nativeSummary)
                    LabeledContent("当前逻辑分辨率", value: "\(display.logicalWidth) × \(display.logicalHeight)")
                    LabeledContent("刷新率", value: display.refreshRate > 0 ? String(format: "%.0f Hz", display.refreshRate.rounded()) : "未知")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func brightnessAndRefreshCard(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("亮度与刷新率")
                        .font(.headline)
                    Spacer()
                    DeskBridgeStatusBadge(
                        text: display.brightnessMode.badgeTitle,
                        tint: display.brightnessMode == .software ? .orange : .green,
                        theme: theme
                    )
                }

                HStack(spacing: 10) {
                    Image(systemName: "sun.min")
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { display.brightness },
                            set: { state.setBrightness($0, for: display) }
                        ),
                        in: (display.brightnessMode == .software ? ColorTemperatureMath.minSoftwareBrightness : 0.0)...1.0
                    )
                    Image(systemName: "sun.max.fill")
                        .foregroundStyle(.secondary)
                    Text("\(Int((display.brightness * 100).rounded()))%")
                        .font(.subheadline.monospacedDigit())
                        .frame(width: 42, alignment: .trailing)
                }

                if display.brightnessMode == .software {
                    Text("当前外接屏未响应 DDC/CI，已自动切换为无闪烁软件 Gamma 调光。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !display.refreshOptions.isEmpty {
                    Divider()
                    HStack(spacing: 8) {
                        Text("刷新率")
                            .font(.subheadline.weight(.medium))
                        ForEach(display.refreshOptions) { option in
                            let isCurrent = abs(option.refreshRate - display.refreshRate) < 0.5
                            DeskBridgeActionButton(
                                option.label,
                                theme: theme,
                                role: isCurrent ? .primary : .secondary
                            ) {
                                state.setRefreshRate(option.refreshRate, for: display)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private func hiDPICard(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("HiDPI 清晰度增强")
                        .font(.headline)
                    Spacer()
                    switch display.hiDPIEvaluation.status {
                    case .alreadyActive:
                        DeskBridgeStatusBadge(text: "已原生开启 HiDPI", tint: .teal, theme: theme)
                    case .nativeAvailable:
                        DeskBridgeStatusBadge(text: "支持原生 HiDPI", tint: .blue, theme: theme)
                    case .unsupported:
                        DeskBridgeStatusBadge(
                            text: display.virtualHiDPIActive ? "虚拟屏镜像运行中" : "支持虚拟屏 HiDPI",
                            tint: display.virtualHiDPIActive ? .teal : .purple,
                            theme: theme
                        )
                    }
                }

                switch display.hiDPIEvaluation.status {
                case .alreadyActive:
                    Text("读取到当前显示器本身已经启用原生 HiDPI（渲染缓冲 \(display.backingPixelWidth) × \(display.backingPixelHeight)），无需再创建虚拟屏。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if !display.hiDPIEvaluation.presets.isEmpty {
                        presetList(presets: display.hiDPIEvaluation.presets, display: display, theme: theme)
                    }

                case .nativeAvailable:
                    Text("该显示器内置了系统原生 HiDPI 缩放档位，可直接切换而无需虚拟屏开销。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    presetList(presets: display.hiDPIEvaluation.presets, display: display, theme: theme)

                case .unsupported:
                    Text("该显示器未暴露原生 HiDPI 模式（支持 1K/2K/带鱼屏等任意分辨率）。DeskBridge 可通过实时虚拟屏镜像渲染 2× 锐利字体与图标，免重启、关闭或退出即恢复。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        DeskBridgeActionButton(
                            display.virtualHiDPIActive ? "关闭虚拟屏 HiDPI 并恢复" : "一键开启推荐 HiDPI",
                            systemImage: display.virtualHiDPIActive ? "xmark.circle" : "sparkles",
                            theme: theme,
                            role: display.virtualHiDPIActive ? .secondary : .primary
                        ) {
                            state.toggleDefaultVirtualHiDPI(for: display)
                        }
                        if let activeSize = display.activeVirtualLogicalSize {
                            Text("当前虚拟逻辑尺寸：\(activeSize)（2× 渲染）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !display.hiDPIEvaluation.presets.isEmpty {
                        presetList(presets: display.hiDPIEvaluation.presets, display: display, theme: theme)
                    }
                }
            }
        }
    }

    private func presetList(presets: [HiDPIPreset], display: DisplayInfo, theme: ResolvedTheme) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(presets.enumerated()), id: \.element.id) { index, preset in
                let isCurrent = display.isCurrentlyHiDPI
                    && display.logicalWidth == preset.logicalWidth
                    && display.logicalHeight == preset.logicalHeight
                Button {
                    state.applyHiDPIPreset(preset, for: display)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)

                        Text("\(preset.logicalWidth) × \(preset.logicalHeight)")
                            .font(.subheadline.monospacedDigit().weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(.primary)

                        Text(preset.strategy == .nativeMode ? "原生 HiDPI" : "虚拟屏 2×")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Spacer()

                        Text("渲染 \(preset.backingWidth) × \(preset.backingHeight)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                        if isCurrent {
                            DeskBridgeStatusBadge(text: "当前", tint: .blue, theme: theme)
                        } else {
                            Text("切换")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(isCurrent ? Color.accentColor.opacity(0.10) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if index < presets.count - 1 {
                    Divider()
                        .padding(.leading, 36)
                }
            }
        }
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(theme == .liquidGlass ? 0.35 : 0.7),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
        )
    }

    private func colorControlCard(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        let profiles = state.colorProfilesByDisplay[display.id] ?? []

        return DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("色彩与描述文件")
                        .font(.headline)
                    Spacer()
                    DeskBridgeActionButton("还原默认色彩", theme: theme, role: .secondary) {
                        state.resetColor(for: display)
                    }
                    .controlSize(.small)
                }

                HStack {
                    Text("ICC 描述文件")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    if profiles.isEmpty {
                        DeskBridgeActionButton("加载描述文件列表", theme: theme, role: .secondary) {
                            state.loadColorProfilesIfNeeded(for: display.id, force: true)
                        }
                        .controlSize(.small)
                    } else {
                        Picker("", selection: Binding(
                            get: { profiles.first(where: \.isCurrent)?.id ?? profiles.first?.id ?? "" },
                            set: { selectedPath in
                                if let option = profiles.first(where: { $0.id == selectedPath }) {
                                    state.selectColorProfile(option, for: display)
                                }
                            }
                        )) {
                            ForEach(profiles) { profile in
                                Text(profile.name).tag(profile.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 280)
                    }
                }

                if display.supportsDDCContrast {
                    HStack(spacing: 10) {
                        Text("硬件对比度")
                            .font(.subheadline)
                            .frame(width: 80, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { display.ddcContrast },
                                set: { state.setDDCContrast($0, for: display) }
                            ),
                            in: 0.0...1.0
                        )
                        Text("\(Int((display.ddcContrast * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .frame(width: 40, alignment: .trailing)
                    }
                }

                Divider()

                Toggle(
                    "启用软件色温与 Gamma 微调",
                    isOn: Binding(
                        get: { display.colorAdjustEnabled },
                        set: { state.updateColorAdjustment(for: display, enabled: $0) }
                    )
                )

                if display.colorAdjustEnabled {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Text("色温")
                                .font(.subheadline)
                                .frame(width: 56, alignment: .leading)
                            Slider(
                                value: Binding(
                                    get: { display.colorTemperatureKelvin },
                                    set: { state.updateColorAdjustment(for: display, kelvin: $0) }
                                ),
                                in: ColorTemperatureMath.minKelvin...ColorTemperatureMath.maxKelvin,
                                step: 50
                            )
                            Text("\(Int(display.colorTemperatureKelvin.rounded())) K")
                                .font(.caption.monospacedDigit())
                                .frame(width: 56, alignment: .trailing)
                        }

                        HStack(spacing: 8) {
                            Text("快捷预设")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach([(4500.0, "暖色护眼"), (6500.0, "标准 D65"), (7500.0, "冷白通透")], id: \.0) { preset in
                                DeskBridgeActionButton(preset.1, theme: theme, role: .secondary) {
                                    state.updateColorAdjustment(for: display, enabled: true, kelvin: preset.0)
                                }
                                .controlSize(.small)
                            }
                        }

                        HStack(spacing: 10) {
                            Text("Gamma")
                                .font(.subheadline)
                                .frame(width: 56, alignment: .leading)
                            Slider(
                                value: Binding(
                                    get: { display.gammaAdjust },
                                    set: { state.updateColorAdjustment(for: display, gamma: $0) }
                                ),
                                in: 0.70...1.40,
                                step: 0.02
                            )
                            Text(String(format: "%.2f", display.gammaAdjust))
                                .font(.caption.monospacedDigit())
                                .frame(width: 56, alignment: .trailing)
                        }

                        Text("提示：开启软件色温时会接管系统色彩查找表；若同时开启系统「夜览」，建议关闭此处微调以避免冲突。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear {
            state.loadColorProfilesIfNeeded(for: display.id)
        }
    }
}
