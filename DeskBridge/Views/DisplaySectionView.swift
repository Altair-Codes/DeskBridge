import SwiftUI

struct DisplaySectionView: View {
    @Environment(AppState.self) private var state
    @State private var showScaledPresets = false
    @State private var showAdvancedOverride = false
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
                        tint: display.brightnessMode == .software ? .orange : (display.brightnessMode == .combined ? .teal : .green),
                        theme: theme
                    )
                }

                SmoothCapsuleSlider(
                    externalValue: display.brightness,
                    range: (display.brightnessMode == .software ? ColorTemperatureMath.minSoftwareBrightness : 0.0)...1.0,
                    leadingIcon: "sun.max.fill",
                    valueWidth: 42,
                    formatText: { "\(Int(($0 * 100).rounded()))%" },
                    onPreview: { state.previewBrightness($0, for: display) },
                    onCommit: { state.setBrightness($0, for: display) }
                )

                if display.brightnessMode.supportsCombinedToggle {
                    let combinedEnabled = state.configuration.displayPreferences[display.storageKey]?.combinedBrightnessEnabled ?? true
                    Toggle(
                        "组合亮度（硬件 DDC + 软件超暗平滑调光）",
                        isOn: Binding(
                            get: { combinedEnabled },
                            set: { state.setCombinedBrightnessEnabled($0, for: display) }
                        )
                    )
                    .font(.subheadline)
                    Text(
                        combinedEnabled
                            ? "已开启 BetterDisplay 同款组合亮度：20%–100% 由高速硬件 DDC 平滑调节，0%–20% 自动无缝衔接软件 Gamma 超暗调光。"
                            : "当前使用纯 DDC 硬件亮度直通调节（0%–100%）。"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else if display.brightnessMode == .software {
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
                    Text("原生 HiDPI 清晰度（保持原分辨率不变）")
                        .font(.headline)
                    Spacer()
                    hiDPIStatusBadge(display: display, theme: theme)
                }

                if display.isBuiltIn {
                    Text("内建 Retina 屏幕已原生运行在 HiDPI（渲染缓冲 \(display.backingPixelWidth) × \(display.backingPixelHeight)），系统单管线渲染无额外开销。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if eval.usableNativePresets.count > 1 {
                        presetList(presets: eval.usableNativePresets, display: display, theme: theme)
                    }
                } else {
                    externalInPlaceHiDPIControls(display: display, theme: theme)
                }
            }
        }
    }

    @ViewBuilder
    private func externalInPlaceHiDPIControls(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        let eval = display.hiDPIEvaluation

        VStack(alignment: .leading, spacing: 12) {
            if display.isOversizedLoDPI {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("检测到屏幕意外处于超大 1× 缩放（\(display.logicalWidth) × \(display.logicalHeight)）")
                            .font(.subheadline.weight(.semibold))
                        Text("此模式会使桌面与鼠标严重缩小并增加 GPU/WindowServer 负载，建议立即恢复为面板原生 \(display.nativeSummary)。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    DeskBridgeActionButton("立即恢复 \(display.nativeSummary)", theme: theme, role: .primary) {
                        Task { await state.recoverFromOversizedLoDPI(for: display) }
                    }
                    .controlSize(.small)
                    .disabled(state.isApplyingDisplayAction)
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if display.isCurrentlyHiDPI {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 12) {
                        Text("当前已在 \(display.logicalWidth) × \(display.logicalHeight) 分辨率下开启系统单管线原生 HiDPI（底层渲染缓冲 \(display.backingSummary)），零虚拟屏、零鼠标偏移。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if display.logicalWidth != display.nativePixelWidth,
                           let nativePreset = eval.usableNativePresets.first(where: \.isNativeResolutionMatch) {
                            DeskBridgeActionButton("切回原分辨率 \(display.nativeSummary) HiDPI", theme: theme, role: .primary) {
                                Task { await state.applyHiDPIPreset(nativePreset, for: display) }
                            }
                            .controlSize(.small)
                            .disabled(state.isApplyingDisplayAction)
                        }
                        if display.canRestoreNativeLoDPI {
                            DeskBridgeActionButton("关闭 HiDPI（恢复 1× LoDPI）", theme: theme, role: .secondary) {
                                state.restoreNativeLoDPI(for: display)
                            }
                            .controlSize(.small)
                            .disabled(state.isApplyingDisplayAction)
                        }
                    }

                    if display.backingPixelWidth > display.nativePixelWidth {
                        Text("超采样性能提示：当前正在使用 \(display.backingSummary) 渲染缓冲对 \(display.nativeSummary) 物理屏幕下采样输出。若出现轻微掉帧，可在上方将刷新率降至 60Hz/75Hz 或临时关闭 HiDPI。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(inPlaceStatusDescription(for: display))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    DeskBridgeActionButton(
                        inPlacePrimaryButtonTitle(for: display),
                        systemImage: "sparkles",
                        theme: theme,
                        role: .primary
                    ) {
                        Task { await state.enableInPlaceNativeHiDPI(for: display) }
                    }
                    .disabled(state.isApplyingDisplayAction)

                    if display.overrideStatus.isValidInstalled && display.canSoftReconnect && !eval.hasInPlaceHiDPIForCurrentResolution {
                        DeskBridgeActionButton("软重连重载配置", theme: theme, role: .secondary) {
                            Task { await state.softReconnectAndActivateHiDPI(for: display) }
                        }
                        .disabled(state.isApplyingDisplayAction)
                    }
                }
            }

            // 4K/5K 屏默认展示标准原生缩放列表；2K/1080p/带鱼屏将改变视野大小的缩放档位默认收起，避免误触缩放
            if !eval.usableNativePresets.isEmpty {
                if display.nativePixelWidth >= 3840 {
                    presetList(presets: eval.usableNativePresets, display: display, theme: theme)
                } else {
                    DisclosureGroup("其他可选缩放档位（会改变桌面视野大小，按需展开）", isExpanded: $showScaledPresets) {
                        presetList(presets: eval.usableNativePresets, display: display, theme: theme)
                            .padding(.top, 8)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            DisclosureGroup("高级 Override 配置与卸载管理", isExpanded: $showAdvancedOverride) {
                advancedOverrideSection(display: display, theme: theme)
                    .padding(.top, 8)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func inPlaceStatusDescription(for display: DisplayInfo) -> String {
        let eval = display.hiDPIEvaluation
        if eval.hasInPlaceHiDPIForCurrentResolution {
            return "系统底层（SkyLight）已具备 \(display.inPlaceTargetSummary) 原生 2× HiDPI 档位。点击下方按钮即可在不放大、不缩小当前桌面的前提下直接开启 Retina 级清晰度。"
        }
        switch display.overrideStatus {
        case .needsUpgrade:
            return "检测到旧版写入的不完整配置文件（缺少 8 字节同尺寸缓冲伴随声明，导致热插拔无效）。点击下方按钮将自动覆盖修复，并在保持 \(display.inPlaceTargetSummary) 原分辨率不变的前提下开启原生 HiDPI。"
        case .installedValid:
            if display.canSoftReconnect {
                return "系统成对 Override 配置已写入，点击下方按钮将自动软重连屏幕并在 \(display.inPlaceTargetSummary) 原分辨率下激活原生 HiDPI。"
            }
            return "系统成对 Override 配置已就绪。当前仅连接这一台屏幕，请重新插拔一次显示器视频线（或注销重登），随后点击按钮即可开启 \(display.inPlaceTargetSummary) 原生 HiDPI。"
        case .notInstalled:
            return "保持您当前的 \(display.inPlaceTargetSummary) 逻辑分辨率一像素不变，通过写入成对系统 Display Override + SkyLight 原生通道开启 2× 超采样清晰度（零虚拟屏、零镜像、不影响鼠标大小）。"
        }
    }

    private func inPlacePrimaryButtonTitle(for display: DisplayInfo) -> String {
        if state.isApplyingDisplayAction {
            return "正在处理显示配置…"
        }
        if display.hiDPIEvaluation.hasInPlaceHiDPIForCurrentResolution {
            return "保持 \(display.inPlaceTargetSummary) 原分辨率开启原生 HiDPI"
        }
        if display.overrideStatus == .needsUpgrade {
            return "修复配置并开启 \(display.inPlaceTargetSummary) 原生 HiDPI"
        }
        return "一键解锁并开启 \(display.inPlaceTargetSummary) 原生 HiDPI"
    }

    @ViewBuilder
    private func hiDPIStatusBadge(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        if display.isBuiltIn {
            DeskBridgeStatusBadge(text: "内建 Retina", tint: .teal, theme: theme)
        } else if display.isCurrentlyHiDPI {
            DeskBridgeStatusBadge(text: "原生 HiDPI 运行中", tint: .teal, theme: theme)
        } else if display.hiDPIEvaluation.hasInPlaceHiDPIForCurrentResolution {
            DeskBridgeStatusBadge(text: "可直接无损开启", tint: .blue, theme: theme)
        } else if display.overrideStatus == .needsUpgrade {
            DeskBridgeStatusBadge(text: "旧配置待升级修复", tint: .orange, theme: theme)
        } else if display.overrideStatus.isValidInstalled {
            DeskBridgeStatusBadge(text: "已写入 · 待重连激活", tint: .orange, theme: theme)
        } else {
            DeskBridgeStatusBadge(text: "LoDPI · 可解锁原生 HiDPI", tint: .secondary, theme: theme)
        }
    }

    @ViewBuilder
    private func advancedOverrideSection(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        let customResolutions = state.configuration.displayPreferences[display.storageKey]?.customHiDPIResolutions ?? []

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("自定义逻辑分辨率")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("宽（如 2304）", text: $customWidthText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 110)
                Text("×")
                    .foregroundStyle(.secondary)
                TextField("高（如 1296）", text: $customHeightText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 110)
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

            HStack(spacing: 10) {
                DeskBridgeActionButton("重写系统 Override 配置", theme: theme, role: .secondary) {
                    Task { await state.installNativeHiDPI(for: display) }
                }
                .controlSize(.small)
                .disabled(state.isApplyingDisplayAction)

                if display.overrideStatus.hasAnyFileOnDisk {
                    DeskBridgeActionButton("移除 Override 并恢复默认", theme: theme, role: .secondary) {
                        Task { await state.uninstallNativeHiDPI(for: display) }
                    }
                    .controlSize(.small)
                    .disabled(state.isApplyingDisplayAction)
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
                    Task { await state.applyHiDPIPreset(preset, for: display) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)

                        Text("\(preset.logicalWidth) × \(preset.logicalHeight)")
                            .font(.subheadline.monospacedDigit().weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(.primary)

                        Text(preset.isNativeResolutionMatch ? "原分辨率原生 HiDPI（不缩放）" : "原生 HiDPI")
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
                    SmoothCapsuleSlider(
                        externalValue: display.ddcContrast,
                        range: 0.0...1.0,
                        title: "硬件对比度",
                        titleWidth: 80,
                        leadingIcon: "circle.lefthalf.filled",
                        valueWidth: 42,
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

/// BetterDisplay 风格全宽胶囊丝滑滑块：支持任意位置点击即拖、1:1 实时跟手反馈与不丢尾包节流
struct SmoothCapsuleSlider: View {
    let externalValue: Double
    let range: ClosedRange<Double>
    var title: String? = nil
    var titleWidth: CGFloat = 60
    var leadingIcon: String? = nil
    var valueWidth: CGFloat = 42
    let formatText: (Double) -> String
    var onPreview: ((Double) -> Void)? = nil
    let onCommit: (Double) -> Void

    @State private var localValue: Double
    @State private var isEditing = false
    @State private var lastPreviewTime: CFAbsoluteTime = 0
    @State private var trailingWork: DispatchWorkItem?

    private let trackHeight: CGFloat = 24
    private let previewInterval: CFAbsoluteTime = 0.016

    init(
        externalValue: Double,
        range: ClosedRange<Double>,
        title: String? = nil,
        titleWidth: CGFloat = 60,
        leadingIcon: String? = nil,
        valueWidth: CGFloat = 42,
        formatText: @escaping (Double) -> String,
        onPreview: ((Double) -> Void)? = nil,
        onCommit: @escaping (Double) -> Void
    ) {
        self.externalValue = externalValue
        self.range = range
        self.title = title
        self.titleWidth = titleWidth
        self.leadingIcon = leadingIcon
        self.valueWidth = valueWidth
        self.formatText = formatText
        self.onPreview = onPreview
        self.onCommit = onCommit
        _localValue = State(initialValue: externalValue)
    }

    private var normalizedFraction: Double {
        let span = max(0.0001, range.upperBound - range.lowerBound)
        return min(max((localValue - range.lowerBound) / span, 0.0), 1.0)
    }

    var body: some View {
        HStack(spacing: 10) {
            if let title {
                Text(title)
                    .font(.subheadline)
                    .frame(width: titleWidth, alignment: .leading)
            }

            GeometryReader { geo in
                let width = max(trackHeight, geo.size.width)
                let knobSize = trackHeight - 4
                let travel = max(1.0, width - knobSize - 4)
                let fillWidth = max(trackHeight, knobSize + 4 + travel * normalizedFraction)

                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.09))
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.75)
                        )

                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.accentColor.opacity(0.75),
                                    Color.accentColor
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: fillWidth, height: trackHeight)

                    HStack(spacing: 0) {
                        if let leadingIcon {
                            Image(systemName: leadingIcon)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(normalizedFraction > 0.14 ? Color.white.opacity(0.95) : Color.secondary)
                                .frame(width: trackHeight, height: trackHeight)
                        }
                        Spacer(minLength: 0)
                    }

                    Circle()
                        .fill(Color.white)
                        .shadow(color: Color.black.opacity(0.18), radius: 2, x: 0, y: 1)
                        .frame(width: knobSize, height: knobSize)
                        .offset(x: 2 + travel * normalizedFraction)
                }
                .contentShape(Capsule(style: .continuous))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            isEditing = true
                            let fraction = min(max((gesture.location.x - (knobSize / 2 + 2)) / travel, 0.0), 1.0)
                            let next = range.lowerBound + fraction * (range.upperBound - range.lowerBound)
                            if abs(next - localValue) > 0.0002 {
                                localValue = next
                                dispatchPreview(next)
                            }
                        }
                        .onEnded { gesture in
                            trailingWork?.cancel()
                            trailingWork = nil
                            let fraction = min(max((gesture.location.x - (knobSize / 2 + 2)) / travel, 0.0), 1.0)
                            let finalValue = range.lowerBound + fraction * (range.upperBound - range.lowerBound)
                            localValue = finalValue
                            isEditing = false
                            onCommit(finalValue)
                        }
                )
            }
            .frame(height: trackHeight)

            Text(formatText(localValue))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: valueWidth, alignment: .trailing)
        }
        .onChange(of: externalValue) { _, newExternal in
            if !isEditing {
                localValue = newExternal
            }
        }
    }

    private func dispatchPreview(_ value: Double) {
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastPreviewTime
        if elapsed >= previewInterval {
            trailingWork?.cancel()
            trailingWork = nil
            lastPreviewTime = now
            onPreview?(value)
            return
        }
        trailingWork?.cancel()
        let delay = max(0.002, previewInterval - elapsed)
        let work = DispatchWorkItem { [value] in
            lastPreviewTime = CFAbsoluteTimeGetCurrent()
            onPreview?(value)
        }
        trailingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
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
    @State private var trailingWork: DispatchWorkItem?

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
                    if !editing {
                        trailingWork?.cancel()
                        trailingWork = nil
                        onCommit(localValue)
                    }
                }
            } else {
                Slider(value: $localValue, in: range) { editing in
                    isEditing = editing
                    if !editing {
                        trailingWork?.cancel()
                        trailingWork = nil
                        onCommit(localValue)
                    }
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
            let elapsed = now - lastPreviewTime
            if elapsed >= 0.016 {
                trailingWork?.cancel()
                trailingWork = nil
                lastPreviewTime = now
                onPreview?(newValue)
            } else {
                trailingWork?.cancel()
                let delay = max(0.002, 0.016 - elapsed)
                let work = DispatchWorkItem { [newValue] in
                    lastPreviewTime = CFAbsoluteTimeGetCurrent()
                    onPreview?(newValue)
                }
                trailingWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
        .onChange(of: externalValue) { _, newExternal in
            if !isEditing {
                localValue = newExternal
            }
        }
    }
}
