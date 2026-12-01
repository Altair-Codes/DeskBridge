import SwiftUI

struct DisplaySectionView: View {
    @Environment(AppState.self) private var state
    @State private var showCustomResolutions = false
    @State private var showOverrideManager = false
    @State private var customWidthText = ""
    @State private var customHeightText = ""

    var body: some View {
        let theme = state.resolvedTheme

        VStack(alignment: .leading, spacing: 14) {
            if state.displays.count > 1 {
                displaySelectorRow(theme: theme)
            }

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
                        text: display.isCurrentlyHiDPI ? "原生 HiDPI" : "LoDPI",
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

                DebouncedDisplaySlider(
                    externalValue: display.brightness,
                    range: (display.brightnessMode == .software ? ColorTemperatureMath.minSoftwareBrightness : 0.0)...1.0,
                    leadingIcon: "sun.min",
                    trailingIcon: "sun.max.fill",
                    formatText: { "\(Int(($0 * 100).rounded()))%" },
                    onPreview: { state.previewBrightness($0, for: display) },
                    onCommit: { state.setBrightness($0, for: display) }
                )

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
                            .disabled(state.isApplyingDisplayAction)
                        }
                    }
                }
            }
        }
    }

    private func hiDPICard(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        let eval = display.hiDPIEvaluation

        return DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("原生 HiDPI 清晰度")
                        .font(.headline)
                    Spacer()
                    hiDPIStatusBadge(display: display, theme: theme)
                }

                switch eval.status {
                case .builtInRetina:
                    Text("内建 Retina 屏幕已原生运行在 HiDPI（渲染缓冲 \(display.backingPixelWidth) × \(display.backingPixelHeight)），系统单管线渲染无额外开销。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if eval.usableNativePresets.count > 1 {
                        presetList(presets: eval.usableNativePresets, display: display, theme: theme)
                    }

                case .usableNativeActive, .usableNativeAvailable:
                    HStack {
                        Text("已解锁系统单管线原生 HiDPI 缩放（已自动隐藏过小的半倍档位），零镜像开销、流畅不卡顿。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if display.canRestoreNativeLoDPI {
                            DeskBridgeActionButton("恢复原始 LoDPI", theme: theme, role: .secondary) {
                                state.restoreNativeLoDPI(for: display)
                            }
                            .controlSize(.small)
                            .disabled(state.isApplyingDisplayAction)
                        }
                    }

                    presetList(presets: eval.usableNativePresets, display: display, theme: theme)

                    DisclosureGroup("管理原生 HiDPI 注入配置", isExpanded: $showOverrideManager) {
                        overrideInjectionControls(display: display, theme: theme, isAlreadyActive: true)
                            .padding(.top, 8)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                case .needsOverrideInjection:
                    Text("当前显示器（\(display.nativeSummary)）未提供原分辨率及实用级原生 HiDPI（已自动过滤不实用的半倍缩放）。可直接写入系统原生 Display Override 配置解锁，**零虚拟屏、零镜像卡顿**。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    overrideInjectionControls(display: display, theme: theme, isAlreadyActive: false)
                }
            }
        }
    }

    @ViewBuilder
    private func hiDPIStatusBadge(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        switch display.hiDPIEvaluation.status {
        case .builtInRetina:
            DeskBridgeStatusBadge(text: "内建 Retina", tint: .teal, theme: theme)
        case .usableNativeActive:
            DeskBridgeStatusBadge(text: "原生 HiDPI 运行中", tint: .teal, theme: theme)
        case .usableNativeAvailable:
            DeskBridgeStatusBadge(text: "可切换原生 HiDPI", tint: .blue, theme: theme)
        case .needsOverrideInjection:
            if display.overrideStatus.isInstalledByDeskBridge {
                DeskBridgeStatusBadge(text: "已注入 · 待重插/重启", tint: .orange, theme: theme)
            } else {
                DeskBridgeStatusBadge(text: "需注入系统原生配置", tint: .purple, theme: theme)
            }
        }
    }

    @ViewBuilder
    private func overrideInjectionControls(display: DisplayInfo, theme: ResolvedTheme, isAlreadyActive: Bool) -> some View {
        let customResolutions = state.configuration.displayPreferences[display.storageKey]?.customHiDPIResolutions ?? []
        let targets = display.hiDPIEvaluation.recommendedOverrideResolutions

        VStack(alignment: .leading, spacing: 10) {
            if !targets.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(isAlreadyActive ? "将写入的原生 HiDPI 档位：" : "推荐解锁的原生 HiDPI 档位（置顶原分辨率）：")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(targets) { res in
                                let isNative = (res.width == display.nativePixelWidth && res.height == display.nativePixelHeight)
                                DeskBridgeStatusBadge(
                                    text: isNative ? "\(res.width)×\(res.height) (原分辨率 2×)" : "\(res.width)×\(res.height)",
                                    tint: isNative ? .blue : .secondary,
                                    theme: theme
                                )
                            }
                        }
                    }
                }
            }

            DisclosureGroup("自定义逻辑分辨率（可选）", isExpanded: $showCustomResolutions) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("宽（如 2304）", text: $customWidthText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 120)
                        Text("×")
                            .foregroundStyle(.secondary)
                        TextField("高（如 1296）", text: $customHeightText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 120)
                        DeskBridgeActionButton("添加", theme: theme, role: .secondary) {
                            if let w = Int(customWidthText.trimmingCharacters(in: .whitespaces)),
                               let h = Int(customHeightText.trimmingCharacters(in: .whitespaces)) {
                                state.addCustomHiDPIResolution(width: w, height: h, for: display)
                                customWidthText = ""
                                customHeightText = ""
                            }
                        }
                        .controlSize(.small)
                    }

                    if !customResolutions.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(customResolutions) { custom in
                                HStack(spacing: 4) {
                                    Text("\(custom.width)×\(custom.height)")
                                        .font(.caption.monospacedDigit())
                                    Button {
                                        state.removeCustomHiDPIResolution(custom, for: display)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                        }
                    }
                }
                .padding(.top, 6)
            }
            .font(.caption)

            HStack(spacing: 10) {
                DeskBridgeActionButton(
                    display.overrideStatus.isInstalledByDeskBridge ? "重新写入原生 HiDPI 配置" : "注入系统原生 HiDPI 配置",
                    systemImage: "sparkles",
                    theme: theme,
                    role: isAlreadyActive ? .secondary : .primary
                ) {
                    Task { await state.installNativeHiDPI(for: display) }
                }
                .disabled(state.isApplyingDisplayAction)

                if display.overrideStatus.isInstalledByDeskBridge {
                    DeskBridgeActionButton("移除注入并还原", theme: theme, role: .secondary) {
                        Task { await state.uninstallNativeHiDPI(for: display) }
                    }
                    .disabled(state.isApplyingDisplayAction)
                }
            }

            if display.overrideStatus.isInstalledByDeskBridge && !isAlreadyActive {
                Text("系统显示配置文件已就绪。请重新插拔显示器线缆或重启 Mac，即可在上方直接切换 \(display.nativeSummary) 原生 HiDPI。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Text("首次注入或卸载需一次 Touch ID / 管理员密码授权，写入后重插显示器或重启生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

                        Text(preset.isNativeResolutionMatch ? "原分辨率 HiDPI" : "原生 HiDPI")
                            .font(.caption)
                            .foregroundStyle(preset.isNativeResolutionMatch ? Color.blue : Color.secondary)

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
                .disabled(state.isApplyingDisplayAction)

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
                    DebouncedDisplaySlider(
                        externalValue: display.ddcContrast,
                        range: 0.0...1.0,
                        title: "硬件对比度",
                        titleWidth: 80,
                        formatText: { "\(Int(($0 * 100).rounded()))%" },
                        onPreview: { state.previewDDCContrast($0, for: display) },
                        onCommit: { state.setDDCContrast($0, for: display) }
                    )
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
                        DebouncedDisplaySlider(
                            externalValue: display.colorTemperatureKelvin,
                            range: ColorTemperatureMath.minKelvin...ColorTemperatureMath.maxKelvin,
                            step: 50,
                            title: "色温",
                            titleWidth: 56,
                            formatText: { "\(Int($0.rounded())) K" },
                            onPreview: { state.previewColorAdjustment(for: display, kelvin: $0) },
                            onCommit: { state.updateColorAdjustment(for: display, kelvin: $0) }
                        )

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

                        DebouncedDisplaySlider(
                            externalValue: display.gammaAdjust,
                            range: 0.70...1.40,
                            step: 0.02,
                            title: "Gamma",
                            titleWidth: 56,
                            formatText: { String(format: "%.2f", $0) },
                            onPreview: { state.previewColorAdjustment(for: display, gamma: $0) },
                            onCommit: { state.updateColorAdjustment(for: display, gamma: $0) }
                        )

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

/// 局部状态防抖滑块：拖动期间只节流通知硬件预览，松手后才提交主状态与磁盘，避免引发整个视图高频重建
struct DebouncedDisplaySlider: View {
    let externalValue: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    var title: String? = nil
    var titleWidth: CGFloat = 60
    var leadingIcon: String? = nil
    var trailingIcon: String? = nil
    var valueWidth: CGFloat = 56
    let formatText: (Double) -> String
    var onPreview: ((Double) -> Void)? = nil
    let onCommit: (Double) -> Void

    @State private var localValue: Double
    @State private var isEditing = false
    @State private var lastPreviewTime: CFAbsoluteTime = 0

    init(
        externalValue: Double,
        range: ClosedRange<Double>,
        step: Double? = nil,
        title: String? = nil,
        titleWidth: CGFloat = 60,
        leadingIcon: String? = nil,
        trailingIcon: String? = nil,
        valueWidth: CGFloat = 56,
        formatText: @escaping (Double) -> String,
        onPreview: ((Double) -> Void)? = nil,
        onCommit: @escaping (Double) -> Void
    ) {
        self.externalValue = externalValue
        self.range = range
        self.step = step
        self.title = title
        self.titleWidth = titleWidth
        self.leadingIcon = leadingIcon
        self.trailingIcon = trailingIcon
        self.valueWidth = valueWidth
        self.formatText = formatText
        self.onPreview = onPreview
        self.onCommit = onCommit
        _localValue = State(initialValue: externalValue)
    }

    var body: some View {
        HStack(spacing: 10) {
            if let title {
                Text(title)
                    .font(.subheadline)
                    .frame(width: titleWidth, alignment: .leading)
            }
            if let leadingIcon {
                Image(systemName: leadingIcon)
                    .foregroundStyle(.secondary)
            }

            if let step {
                Slider(value: $localValue, in: range, step: step) { editing in
                    isEditing = editing
                    if !editing { onCommit(localValue) }
                }
            } else {
                Slider(value: $localValue, in: range) { editing in
                    isEditing = editing
                    if !editing { onCommit(localValue) }
                }
            }

            if let trailingIcon {
                Image(systemName: trailingIcon)
                    .foregroundStyle(.secondary)
            }
            Text(formatText(localValue))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: valueWidth, alignment: .trailing)
        }
        .onChange(of: localValue) { _, newValue in
            guard isEditing else { return }
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastPreviewTime >= 0.024 {
                lastPreviewTime = now
                onPreview?(newValue)
            }
        }
        .onChange(of: externalValue) { _, newExternal in
            if !isEditing {
                localValue = newExternal
            }
        }
    }
}
