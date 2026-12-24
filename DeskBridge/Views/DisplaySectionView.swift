import SwiftUI

struct DisplaySectionView: View {
    @Environment(AppState.self) private var state
    @State private var showScaledPresets = false
    @State private var showAdvancedOverride = false
    @State private var showAllDisplayModes = false
    @State private var filterHiDPIModesOnly = false
    @State private var showImageAdjustments = false
    @State private var showDDCAdvanced = false
    @State private var showDDCFactoryResetAlert = false
    @State private var customWidthText = ""
    @State private var customHeightText = ""
    @State private var customInputName = ""
    @State private var customInputVCPHex = ""
    @State private var newAppRuleBundleID = ""
    @State private var newAppRuleName = ""
    @State private var newAppRuleMode: PerAppColorMode = .colorAccuratePassthrough
    @State private var miniMaxAPIKeyInput = ""
    @State private var miniMaxIntentInput = ""
    @State private var miniMaxSaveBundleID = ""
    @State private var miniMaxSaveAppName = ""
    @State private var latitudeInput = ""
    @State private var longitudeInput = ""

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
                smartEyeCareAndAmbientCard(display: display, theme: theme)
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

                DeskBridgeFlowLayout(spacing: 16, lineSpacing: 6) {
                    LabeledContent("屏幕类型", value: "\(display.hardwareTypeLabel)（\(display.arrangementRole.title)）")
                        .fixedSize()
                    LabeledContent("物理分辨率", value: display.nativeSummary)
                        .fixedSize()
                    LabeledContent("当前逻辑分辨率", value: "\(display.logicalWidth) × \(display.logicalHeight)")
                        .fixedSize()
                    LabeledContent(
                        "刷新率 / 色深",
                        value: "\(display.refreshRate > 0 ? String(format: "%.0f Hz", display.refreshRate.rounded()) : "Auto")\(display.currentIsVariableRefresh ? " VRR" : "") · \(display.currentBitsPerSample)-bit"
                    )
                    .fixedSize()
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
                            ? "已开启组合亮度：20%–100% 由高速硬件 DDC 平滑调节，0%–20% 自动无缝衔接软件 Gamma 超暗调光。"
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
                    VStack(alignment: .leading, spacing: 8) {
                        Text("刷新率（支持固定与 VRR 可变刷新率）")
                            .font(.subheadline.weight(.medium))
                        DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
                            ForEach(display.refreshOptions) { option in
                                let isCurrent = (option.modeNumber != nil)
                                    ? (abs(option.refreshRate - display.refreshRate) < 0.5 && option.isVariable == display.currentIsVariableRefresh)
                                    : (abs(option.refreshRate - display.refreshRate) < 0.5)
                                DeskBridgeActionButton(
                                    option.label,
                                    theme: theme,
                                    role: isCurrent ? .primary : .secondary
                                ) {
                                    state.setRefreshOption(option, for: display)
                                }
                                .controlSize(.small)
                                .disabled(state.isApplyingDisplayAction)
                            }
                        }
                    }
                }

                if display.colorDepthOptions.count > 1 || display.canRotate {
                    Divider()
                    DeskBridgeFlowLayout(spacing: 18, lineSpacing: 8) {
                        if display.colorDepthOptions.count > 1 {
                            HStack(spacing: 6) {
                                Text("色深")
                                    .font(.subheadline.weight(.medium))
                                ForEach(display.colorDepthOptions) { opt in
                                    DeskBridgeActionButton(
                                        "\(opt.bitsPerSample) bit",
                                        theme: theme,
                                        role: opt.bitsPerSample == display.currentBitsPerSample ? .primary : .secondary
                                    ) {
                                        state.setColorDepth(bitsPerSample: opt.bitsPerSample, for: display)
                                    }
                                    .controlSize(.small)
                                    .disabled(state.isApplyingDisplayAction)
                                }
                            }
                        }

                        if display.canRotate {
                            HStack(spacing: 6) {
                                Text("屏幕旋转")
                                    .font(.subheadline.weight(.medium))
                                ForEach([0, 90, 180, 270], id: \.self) { angle in
                                    DeskBridgeActionButton(
                                        "\(angle)°",
                                        theme: theme,
                                        role: display.rotationDegrees == angle ? .primary : .secondary
                                    ) {
                                        state.setRotation(degrees: angle, for: display)
                                    }
                                    .controlSize(.small)
                                    .disabled(state.isApplyingDisplayAction)
                                }
                            }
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
                    Text("当前已在 \(display.logicalWidth) × \(display.logicalHeight) 分辨率下开启系统单管线原生 HiDPI（底层渲染缓冲 \(display.backingSummary)），零虚拟屏、零鼠标偏移。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if display.logicalWidth != display.nativePixelWidth || display.canRestoreNativeLoDPI {
                        DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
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

                DeskBridgeFlowLayout(spacing: 10, lineSpacing: 8) {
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

            DisclosureGroup("全部显示模式与收藏（共 \(display.modeItems.count) 项 · 含 VRR / 位深）", isExpanded: $showAllDisplayModes) {
                fullDisplayModesSection(display: display, theme: theme)
                    .padding(.top, 8)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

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
                DeskBridgeFlowLayout(spacing: 6, lineSpacing: 6) {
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

            DeskBridgeFlowLayout(spacing: 10, lineSpacing: 8) {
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
                            .lineLimit(1)
                            .foregroundStyle(.primary)

                        Text(preset.isNativeResolutionMatch ? "原分辨率原生 HiDPI（不缩放）" : "原生 HiDPI")
                            .font(.caption)
                            .lineLimit(1)
                            .foregroundStyle(preset.isNativeResolutionMatch ? Color.blue : Color.secondary)

                        Spacer(minLength: 8)

                        Text("渲染 \(preset.backingWidth) × \(preset.backingHeight)")
                            .font(.caption.monospacedDigit())
                            .lineLimit(1)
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
        let displayPref = state.configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        let adj = displayPref.imageAdjustment
        let ddcState = state.ddcAdvancedByDisplay[display.id] ?? DDCAdvancedState()

        return DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("色彩、图像调整与硬件 DDC")
                        .font(.headline)
                    if let sourceBadge = state.activeColorSourceByDisplay[display.id]?.badgeTitle {
                        DeskBridgeStatusBadge(text: sourceBadge, tint: .orange, theme: theme)
                    }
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

                        DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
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
                    }
                }

                Divider()

                DisclosureGroup("专业图像调整（对比度 / 增益 / RGB 分通道伽马增益 / 欠扫描）", isExpanded: $showImageAdjustments) {
                    VStack(alignment: .leading, spacing: 10) {
                        DebouncedDisplaySlider(
                            externalValue: adj.contrast,
                            range: -0.40...0.40,
                            step: 0.02,
                            title: "软件对比度",
                            titleWidth: 88,
                            formatText: { String(format: "%+.0f%%", $0 * 100) },
                            onPreview: { v in state.previewImageAdjustment(for: display) { $0.contrast = v } },
                            onCommit: { v in state.updateImageAdjustment(for: display) { $0.contrast = v } }
                        )
                        DebouncedDisplaySlider(
                            externalValue: adj.gain,
                            range: 0.60...1.30,
                            step: 0.02,
                            title: "总增益",
                            titleWidth: 88,
                            formatText: { "\(Int(($0 * 100).rounded()))%" },
                            onPreview: { v in state.previewImageAdjustment(for: display) { $0.gain = v } },
                            onCommit: { v in state.updateImageAdjustment(for: display) { $0.gain = v } }
                        )
                        DebouncedDisplaySlider(
                            externalValue: adj.gammaRed,
                            range: 0.60...1.40,
                            step: 0.02,
                            title: "伽马（红）",
                            titleWidth: 88,
                            formatText: { String(format: "%.2f", $0) },
                            onPreview: { v in state.previewImageAdjustment(for: display) { $0.gammaRed = v } },
                            onCommit: { v in state.updateImageAdjustment(for: display) { $0.gammaRed = v } }
                        )
                        DebouncedDisplaySlider(
                            externalValue: adj.gammaGreen,
                            range: 0.60...1.40,
                            step: 0.02,
                            title: "伽马（绿）",
                            titleWidth: 88,
                            formatText: { String(format: "%.2f", $0) },
                            onPreview: { v in state.previewImageAdjustment(for: display) { $0.gammaGreen = v } },
                            onCommit: { v in state.updateImageAdjustment(for: display) { $0.gammaGreen = v } }
                        )
                        DebouncedDisplaySlider(
                            externalValue: adj.gammaBlue,
                            range: 0.60...1.40,
                            step: 0.02,
                            title: "伽马（蓝）",
                            titleWidth: 88,
                            formatText: { String(format: "%.2f", $0) },
                            onPreview: { v in state.previewImageAdjustment(for: display) { $0.gammaBlue = v } },
                            onCommit: { v in state.updateImageAdjustment(for: display) { $0.gammaBlue = v } }
                        )
                        DebouncedDisplaySlider(
                            externalValue: adj.gainRed,
                            range: 0.60...1.30,
                            step: 0.02,
                            title: "增益（红）",
                            titleWidth: 88,
                            formatText: { "\(Int(($0 * 100).rounded()))%" },
                            onPreview: { v in state.previewImageAdjustment(for: display) { $0.gainRed = v } },
                            onCommit: { v in state.updateImageAdjustment(for: display) { $0.gainRed = v } }
                        )
                        DebouncedDisplaySlider(
                            externalValue: adj.gainGreen,
                            range: 0.60...1.30,
                            step: 0.02,
                            title: "增益（绿）",
                            titleWidth: 88,
                            formatText: { "\(Int(($0 * 100).rounded()))%" },
                            onPreview: { v in state.previewImageAdjustment(for: display) { $0.gainGreen = v } },
                            onCommit: { v in state.updateImageAdjustment(for: display) { $0.gainGreen = v } }
                        )
                        DebouncedDisplaySlider(
                            externalValue: adj.gainBlue,
                            range: 0.60...1.30,
                            step: 0.02,
                            title: "增益（蓝）",
                            titleWidth: 88,
                            formatText: { "\(Int(($0 * 100).rounded()))%" },
                            onPreview: { v in state.previewImageAdjustment(for: display) { $0.gainBlue = v } },
                            onCommit: { v in state.updateImageAdjustment(for: display) { $0.gainBlue = v } }
                        )

                        if let underscan = display.underscanRatio {
                            DebouncedDisplaySlider(
                                externalValue: underscan,
                                range: 0.85...1.0,
                                step: 0.01,
                                title: "欠扫描",
                                titleWidth: 88,
                                formatText: { "\(Int(($0 * 100).rounded()))%" },
                                onPreview: { state.previewUnderscan($0, for: display) },
                                onCommit: { state.setUnderscan($0, for: display) }
                            )
                        }

                        DeskBridgeActionButton("重置图像调整", theme: theme, role: .secondary) {
                            state.updateImageAdjustment(for: display) { $0 = ImageAdjustmentPreference() }
                        }
                        .controlSize(.small)
                    }
                    .padding(.top, 8)
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if !display.isBuiltIn {
                    DisclosureGroup("完整 DDC 硬件控制与输入源切换（RGB 增益 / 黑电平 / 电源 / 输入源）", isExpanded: $showDDCAdvanced) {
                        ddcAdvancedSection(display: display, ddcState: ddcState, customInputs: displayPref.customInputSources, theme: theme)
                            .padding(.top, 8)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .onChange(of: showDDCAdvanced) { _, expanded in
                        if expanded && !ddcState.isLoaded {
                            state.loadDDCAdvancedState(for: display)
                        }
                    }
                }
            }
        }
        .onAppear {
            state.loadColorProfilesIfNeeded(for: display.id)
        }
        .alert("确认重置显示器硬件出厂设置？", isPresented: $showDDCFactoryResetAlert) {
            Button("取消", role: .cancel) {}
            Button("确认重置", role: .destructive) {
                state.performDDCFactoryReset(for: display)
            }
        } message: {
            Text("该操作将向「\(display.name)」发送 DDC 0x04 出厂重置指令，可能会重置显示器自身的 OSD 亮度、色温与语言设定。")
        }
    }

    @ViewBuilder
    private func fullDisplayModesSection(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        let favKeys = Set(state.configuration.displayPreferences[display.storageKey]?.favoriteModeKeys ?? [])
        let visibleModes = display.modeItems.filter { item in
            (!filterHiDPIModesOnly || item.isHiDPI)
        }
        let sortedModes = visibleModes.sorted { lhs, rhs in
            let lFav = favKeys.contains(lhs.favoriteKey)
            let rFav = favKeys.contains(rhs.favoriteKey)
            if lFav != rFav { return lFav }
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            return false
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("仅显示 HiDPI 模式", isOn: $filterHiDPIModesOnly)
                Spacer()
                Text("D=默认  N=原生  C=当前")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(sortedModes) { item in
                        let isFav = favKeys.contains(item.favoriteKey)
                        HStack(spacing: 8) {
                            Button {
                                state.toggleFavoriteMode(item, for: display)
                            } label: {
                                Image(systemName: isFav ? "star.fill" : "star")
                                    .foregroundStyle(isFav ? .yellow : .secondary)
                            }
                            .buttonStyle(.plain)

                            Text(item.isCurrent ? "C" : (item.isNative ? "N" : (item.isDefault ? "D" : "·")))
                                .font(.caption2.monospaced().weight(.bold))
                                .frame(width: 18, height: 18)
                                .background(item.isCurrent ? Color.accentColor : Color.primary.opacity(0.08), in: Circle())
                                .foregroundStyle(item.isCurrent ? .white : .secondary)

                            Text("\(item.logicalWidth)×\(item.logicalHeight)")
                                .font(.subheadline.monospacedDigit().weight(item.isCurrent ? .semibold : .regular))
                                .foregroundStyle(.primary)

                            if item.isHiDPI {
                                Image(systemName: "sparkles")
                                    .font(.caption2)
                                    .foregroundStyle(.teal)
                            }

                            Spacer()

                            Group {
                                Text(item.aspectLabel)
                                Text(item.refreshTag)
                                Text("\(item.bitsPerSample)bit")
                            }
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))

                            Button(item.isCurrent ? "当前" : "切换") {
                                Task { await state.applyDisplayModeItem(item, for: display) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(item.isCurrent || state.isApplyingDisplayAction)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(item.isCurrent ? Color.accentColor.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .frame(maxHeight: 240)
        }
    }

    @ViewBuilder
    private func smartEyeCareAndAmbientCard(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        let eyeCare = state.configuration.eyeCare
        let ambient = state.configuration.ambientCamera

        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("智能护眼、原彩与按 App 调色")
                        .font(.headline)
                    Spacer()
                    if let badge = state.activeColorSourceByDisplay[display.id]?.badgeTitle {
                        DeskBridgeStatusBadge(text: badge, tint: .teal, theme: theme)
                    } else {
                        DeskBridgeStatusBadge(text: "常规标准", tint: .secondary, theme: theme)
                    }
                }

                // 1. 护眼与定时护眼
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("启用护眼模式（滤蓝光柔和暖色）", isOn: Binding(
                        get: { eyeCare.enabled },
                        set: { enabled in state.updateEyeCare { $0.enabled = enabled } }
                    ))
                    .font(.subheadline.weight(.medium))

                    if eyeCare.enabled {
                        Toggle("按时间段定时自动开启（支持平滑过渡）", isOn: Binding(
                            get: { eyeCare.scheduleEnabled },
                            set: { on in state.updateEyeCare { $0.scheduleEnabled = on } }
                        ))
                        .font(.caption)

                        if eyeCare.scheduleEnabled {
                            DeskBridgeFlowLayout(spacing: 12, lineSpacing: 8) {
                                Picker("开始时间", selection: Binding(
                                    get: { eyeCare.startHour },
                                    set: { h in state.updateEyeCare { $0.startHour = h } }
                                )) {
                                    ForEach(0..<24, id: \.self) { hour in
                                        Text(String(format: "%02d:00", hour)).tag(hour)
                                    }
                                }
                                .frame(width: 145)

                                Picker("结束时间", selection: Binding(
                                    get: { eyeCare.endHour },
                                    set: { h in state.updateEyeCare { $0.endHour = h } }
                                )) {
                                    ForEach(0..<24, id: \.self) { hour in
                                        Text(String(format: "%02d:00", hour)).tag(hour)
                                    }
                                }
                                .frame(width: 145)

                                Picker("平滑过渡", selection: Binding(
                                    get: { eyeCare.transitionMinutes },
                                    set: { m in state.updateEyeCare { $0.transitionMinutes = m } }
                                )) {
                                    ForEach([5, 15, 30, 60], id: \.self) { mins in
                                        Text("\(mins) 分钟").tag(mins)
                                    }
                                }
                                .frame(width: 145)
                            }
                            .font(.caption)
                        }

                        DebouncedDisplaySlider(
                            externalValue: eyeCare.targetKelvin,
                            range: 2700...5500,
                            step: 100,
                            title: "护眼色温",
                            titleWidth: 72,
                            formatText: { "\(Int($0.rounded())) K" },
                            onCommit: { v in state.updateEyeCare { $0.targetKelvin = v } }
                        )
                    }
                }

                Divider()

                // 1.5 日照节律与位置校准
                solarLocationSection(theme: theme)

                Divider()

                // 2. 摄像头环境光感知与模拟原彩
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Toggle("摄像头环境光感知与原彩调节（默认关闭 · 低频单帧快拍）", isOn: Binding(
                            get: { ambient.enabled },
                            set: { enabled in Task { await state.setAmbientCameraEnabled(enabled) } }
                        ))
                        .font(.subheadline.weight(.medium))
                        Spacer()
                        if ambient.enabled {
                            DeskBridgeStatusBadge(
                                text: ambient.calibration != nil ? "已校准顶光" : "未校准顶光",
                                tint: ambient.calibration != nil ? .green : .orange,
                                theme: theme
                            )
                        }
                    }

                    if let camMsg = state.ambientCameraMessage {
                        Text(camMsg)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if ambient.enabled {
                        DeskBridgeFlowLayout(spacing: 10, lineSpacing: 8) {
                            Picker("物理摄像头", selection: Binding(
                                get: { ambient.preferredCameraUniqueID ?? state.availableCameras.first?.uniqueID ?? "" },
                                set: { uid in state.updateAmbientCamera { $0.preferredCameraUniqueID = uid.isEmpty ? nil : uid } }
                            )) {
                                if state.availableCameras.isEmpty {
                                    Text("未发现本地物理摄像头").tag("")
                                } else {
                                    ForEach(state.availableCameras) { cam in
                                        Text(cam.localizedName).tag(cam.uniqueID)
                                    }
                                }
                            }
                            .frame(width: 220)

                            Picker("策略", selection: Binding(
                                get: { ambient.samplingMode },
                                set: { mode in state.updateAmbientCamera { $0.samplingMode = mode } }
                            )) {
                                ForEach(AmbientSamplingMode.allCases, id: \.self) { mode in
                                    Text(mode == .adaptiveBackoff ? "智能退避" : "仅手动/唤醒").tag(mode)
                                }
                            }
                            .frame(width: 165)

                            if ambient.samplingMode == .adaptiveBackoff {
                                Picker("基准间隔", selection: Binding(
                                    get: { ambient.sampleIntervalSeconds },
                                    set: { sec in state.updateAmbientCamera { $0.sampleIntervalSeconds = sec } }
                                )) {
                                    ForEach([30, 60, 120, 300], id: \.self) { sec in
                                        Text("每 \(sec) 秒").tag(sec)
                                    }
                                }
                                .frame(width: 135)
                            }
                        }
                        .font(.caption)

                        DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
                            DeskBridgeActionButton(
                                state.isCalibratingCamera ? "正在校准顶光..." : "一键校准当前顶光",
                                systemImage: "scope",
                                theme: theme,
                                role: ambient.calibration == nil ? .primary : .secondary
                            ) {
                                Task { await state.calibrateAmbientCamera() }
                            }
                            .controlSize(.small)
                            .disabled(state.isCalibratingCamera)

                            DeskBridgeActionButton("立即采样一次", theme: theme, role: .secondary) {
                                state.triggerAmbientSampleOnce()
                            }
                            .controlSize(.small)

                            if ambient.calibration != nil {
                                Button("清除校准") {
                                    state.updateAmbientCamera { $0.calibration = nil }
                                }
                                .buttonStyle(.plain)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }

                        DeskBridgeFlowLayout(spacing: 14, lineSpacing: 6) {
                            Toggle("自动调节显示器亮度", isOn: Binding(
                                get: { ambient.autoBrightnessEnabled },
                                set: { v in state.updateAmbientCamera { $0.autoBrightnessEnabled = v } }
                            ))
                            Toggle("模拟原彩比例补偿", isOn: Binding(
                                get: { ambient.trueToneEnabled },
                                set: { v in state.updateAmbientCamera { $0.trueToneEnabled = v } }
                            ))
                            Toggle("允许偏冷(>6500K)", isOn: Binding(
                                get: { ambient.allowCoolShiftAbove6500K },
                                set: { v in state.updateAmbientCamera { $0.allowCoolShiftAbove6500K = v } }
                            ))
                        }
                        .font(.caption)

                        DebouncedDisplaySlider(
                            externalValue: ambient.trueToneStrength,
                            range: 0.1...1.0,
                            step: 0.05,
                            title: "原彩强度",
                            titleWidth: 72,
                            formatText: { "\(Int(($0 * 100).rounded()))%" },
                            onCommit: { v in state.updateAmbientCamera { $0.trueToneStrength = v } }
                        )

                        if let reading = state.latestAmbientReading {
                            Text(String(
                                format: "最近采样（%@）：顶光亮度 %.0f%% · 估算色温 %.0fK（RGB %.2f : %.2f : %.2f）· 仅变化超阈值时 3 秒无感过渡",
                                reading.isCalibrated ? "已校准" : "未校准",
                                reading.luma * 100,
                                reading.estimatedKelvin,
                                reading.meanR,
                                reading.meanG,
                                reading.meanB
                            ))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        } else {
                            Text("针对低帧率摄像头采用顶部边缘加权与曝光收敛等待，且仅当顶光或房间色温发生明显变化时才平滑调节。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("检测到外接/内置摄像头后，开启可自动采房间顶光并按变化触发平滑微调；默认锁定不超过 6500K 以免屏幕偏冷蓝。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                // 3. 按 App 自动调色
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("按指定 App 自动调色（最高优先 · 切离自动还原）")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Menu("从运行中 App 添加") {
                            ForEach(state.runningApps, id: \.bundleID) { app in
                                Button("\(app.name)（\(app.bundleID)）") {
                                    newAppRuleName = app.name
                                    newAppRuleBundleID = app.bundleID
                                }
                            }
                        }
                        .controlSize(.small)
                    }

                    HStack(spacing: 8) {
                        TextField("App 名称", text: $newAppRuleName)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 140)
                        TextField("Bundle ID（如 com.apple.FinalCut）", text: $newAppRuleBundleID)
                            .textFieldStyle(.roundedBorder)
                        Picker("", selection: $newAppRuleMode) {
                            ForEach(PerAppColorMode.allCases, id: \.self) { m in
                                Text(m == .colorAccuratePassthrough ? "精准直通" : "自定义").tag(m)
                            }
                        }
                        .frame(width: 96)
                        DeskBridgeActionButton("添加规则", theme: theme, role: .secondary) {
                            let bid = newAppRuleBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !bid.isEmpty else { return }
                            let appTitle = newAppRuleName.trimmingCharacters(in: .whitespacesAndNewlines)
                            let curPref = state.configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
                            let rule = PerAppColorRule(
                                bundleID: bid,
                                appName: appTitle.isEmpty ? bid : appTitle,
                                enabled: true,
                                mode: newAppRuleMode,
                                colorTemperatureKelvin: newAppRuleMode == .colorAccuratePassthrough ? 6500 : curPref.colorTemperatureKelvin,
                                imageAdjustment: newAppRuleMode == .colorAccuratePassthrough ? ImageAdjustmentPreference() : curPref.imageAdjustment
                            )
                            state.addPerAppColorRule(rule)
                            newAppRuleBundleID = ""
                            newAppRuleName = ""
                        }
                        .controlSize(.small)
                    }

                    if state.configuration.perAppColorRules.isEmpty {
                        Text("可先将正在运行的软件加入列表；例如给修图/剪辑软件设「精准直通」自动暂停护眼和原彩，切回浏览器或编辑器立即恢复护眼。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(state.configuration.perAppColorRules) { rule in
                            HStack(spacing: 8) {
                                Toggle("", isOn: Binding(
                                    get: { rule.enabled },
                                    set: { val in state.updatePerAppColorRule(id: rule.id) { $0.enabled = val } }
                                ))
                                .labelsHidden()
                                Text(rule.appName)
                                    .font(.caption.weight(.medium))
                                Text(rule.bundleID)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                DeskBridgeStatusBadge(
                                    text: rule.mode == .colorAccuratePassthrough ? "精准直通" : "\(Int(rule.colorTemperatureKelvin.rounded()))K",
                                    tint: rule.mode == .colorAccuratePassthrough ? .teal : .blue,
                                    theme: theme
                                )
                                Button {
                                    state.removePerAppColorRule(id: rule.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Divider()

                // 4. MiniMax AI 智能调色助手
                VStack(alignment: .leading, spacing: 8) {
                    DeskBridgeFlowLayout(spacing: 8, lineSpacing: 6) {
                        Label("MiniMax AI 智能调色分析", systemImage: "wand.and.stars")
                            .font(.subheadline.weight(.medium))
                            .fixedSize(horizontal: true, vertical: true)
                        DeskBridgeStatusBadge(
                            text: state.aiContextSummaryText(),
                            tint: .blue,
                            theme: theme
                        )
                        if state.configuration.ambientCamera.aiAnchorByDisplay[display.storageKey] != nil {
                            DeskBridgeStatusBadge(text: "AI 锚点跟踪中", tint: .purple, theme: theme)
                            Button("清除锚点") {
                                state.clearAIAnchor(for: display)
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        DeskBridgeStatusBadge(
                            text: state.miniMaxAPIKeyConfigured ? "Key 已存 Keychain" : "未配置 Key",
                            tint: state.miniMaxAPIKeyConfigured ? .green : .secondary,
                            theme: theme
                        )
                    }

                    HStack(spacing: 8) {
                        SecureField("输入自己的 MiniMax API Key（存系统 Keychain）", text: $miniMaxAPIKeyInput)
                            .textFieldStyle(.roundedBorder)
                        DeskBridgeActionButton("保存 Key", theme: theme, role: .secondary) {
                            state.saveMiniMaxAPIKey(miniMaxAPIKeyInput)
                            miniMaxAPIKeyInput = ""
                        }
                        .controlSize(.small)
                        if state.miniMaxAPIKeyConfigured {
                            DeskBridgeActionButton("清除", theme: theme, role: .secondary) {
                                state.clearMiniMaxAPIKey()
                            }
                            .controlSize(.small)
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("模型名称（如 MiniMax-M4）", text: Binding(
                            get: { state.configuration.miniMax.modelName },
                            set: { v in state.updateMiniMaxPreference { $0.modelName = v } }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 180)

                        TextField("场景偏好（如 夜间写代码护眼 / 观影对比度）", text: $miniMaxIntentInput)
                            .textFieldStyle(.roundedBorder)

                        DeskBridgeActionButton(state.isAnalyzingMiniMax ? "分析中..." : "AI 生成方案", theme: theme, role: .primary) {
                            Task { await state.analyzeDisplayColorWithMiniMax(for: display, userIntent: miniMaxIntentInput) }
                        }
                        .controlSize(.small)
                        .disabled(state.isAnalyzingMiniMax || !state.miniMaxAPIKeyConfigured)
                    }

                    if let aiMsg = state.miniMaxMessage {
                        Text(aiMsg)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if let rec = state.miniMaxRecommendation {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("AI 建议：亮度 \(Int((rec.brightness * 100).rounded()))% · 色温 \(Int(rec.colorTemperatureKelvin.rounded()))K · 对比度 \(String(format: "%+.0f%%", rec.contrast * 100)) · Gamma \(String(format: "%.2f", rec.gamma)) · RGB(\(String(format: "%.2f/%.2f/%.2f", rec.gainRed, rec.gainGreen, rec.gainBlue)))")
                                .font(.caption.weight(.medium))
                            Text(rec.rationale)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
                                DeskBridgeActionButton("应用到当前屏幕", theme: theme, role: .primary) {
                                    state.applyMiniMaxRecommendation(rec, for: display)
                                }
                                .controlSize(.small)

                                TextField("目标 Bundle ID", text: $miniMaxSaveBundleID)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 170)
                                TextField("App 名", text: $miniMaxSaveAppName)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 110)

                                DeskBridgeActionButton("存为 App 规则", theme: theme, role: .secondary) {
                                    let bid = miniMaxSaveBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !bid.isEmpty else { return }
                                    let appTitle = miniMaxSaveAppName.trimmingCharacters(in: .whitespacesAndNewlines)
                                    state.saveMiniMaxRecommendationAsAppRule(rec, bundleID: bid, appName: appTitle.isEmpty ? bid : appTitle)
                                }
                                .controlSize(.small)
                            }
                        }
                        .padding(10)
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        Text("隐私承诺：仅提交显示器规格、时间与纯数值光线/RGB 比例给 MiniMax 模型分析，绝不上传摄像头图像。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear {
            if state.configuration.ambientCamera.enabled { state.refreshAvailableCameras() }
            state.refreshMiniMaxKeyStatus()
            state.refreshRunningApps()
            state.refreshSolarSchedule()
            latitudeInput = String(format: "%.4f", state.configuration.solarLocation.latitude)
            longitudeInput = String(format: "%.4f", state.configuration.solarLocation.longitude)
        }
    }

    @ViewBuilder
    private func solarLocationSection(theme: ResolvedTheme) -> some View {
        let solar = state.configuration.solarLocation
        let sched = state.solarSchedule

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("基于所在地日出/天黑曲线护眼", isOn: Binding(
                    get: { solar.enabled },
                    set: { enabled in state.updateSolarLocation { $0.enabled = enabled } }
                ))
                .font(.subheadline.weight(.medium))
                Spacer()
                if solar.enabled {
                    DeskBridgeStatusBadge(
                        text: "\(sched.cityName) · \(sched.phase.title)",
                        tint: sched.nightBlend > 0.1 ? .orange : .teal,
                        theme: theme
                    )
                }
            }

            if solar.enabled {
                DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
                    Menu("预设城市：\(solar.cityName)") {
                        ForEach(SolarCityPreset.chinaPresets) { city in
                            Button("\(city.name)（\(String(format: "%.2f°, %.2f°", city.latitude, city.longitude))）") {
                                state.updateSolarLocation {
                                    $0.cityName = city.name
                                    $0.latitude = city.latitude
                                    $0.longitude = city.longitude
                                }
                                latitudeInput = String(format: "%.4f", city.latitude)
                                longitudeInput = String(format: "%.4f", city.longitude)
                            }
                        }
                    }
                    .controlSize(.small)

                    HStack(spacing: 6) {
                        Text("纬度")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("34.7466", text: $latitudeInput)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 78)

                        Text("经度")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("113.6253", text: $longitudeInput)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 82)
                    }

                    DeskBridgeActionButton("应用坐标", theme: theme, role: .secondary) {
                        if let lat = Double(latitudeInput.trimmingCharacters(in: .whitespaces)),
                           let lon = Double(longitudeInput.trimmingCharacters(in: .whitespaces)),
                           (-89.5...89.5).contains(lat), (-180...180).contains(lon) {
                            state.updateSolarLocation {
                                $0.latitude = lat
                                $0.longitude = lon
                                $0.cityName = "自定义坐标"
                            }
                        }
                    }
                    .controlSize(.small)

                    DeskBridgeActionButton(
                        state.isDetectingLocation ? "定位中..." : "自动获取当前位置",
                        systemImage: "location",
                        theme: theme,
                        role: .secondary
                    ) {
                        Task {
                            await state.detectCurrentLocation()
                            latitudeInput = String(format: "%.4f", state.configuration.solarLocation.latitude)
                            longitudeInput = String(format: "%.4f", state.configuration.solarLocation.longitude)
                        }
                    }
                    .controlSize(.small)
                    .disabled(state.isDetectingLocation)
                }

                DebouncedDisplaySlider(
                    externalValue: solar.nightTargetKelvin,
                    range: 3400...6000,
                    step: 100,
                    title: "天黑目标色温",
                    titleWidth: 88,
                    formatText: { "\(Int($0.rounded())) K" },
                    onCommit: { v in state.updateSolarLocation { $0.nightTargetKelvin = v } }
                )

                Text("\(sched.summaryText) · 太阳高度角 \(String(format: "%.1f°", sched.solarElevationDegrees))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if let locMsg = state.locationStatusMessage {
                    Text(locMsg)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            } else {
                Text("未开启日照参考时，仅按手动调色、定时护眼或摄像头实时采样控制色彩。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func ddcAdvancedSection(
        display: DisplayInfo,
        ddcState: DDCAdvancedState,
        customInputs: [CustomInputSourceItem],
        theme: ResolvedTheme
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("通过显示线向固件下发原生 VCP 指令（不同品牌显示器支持的码位略有差异）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                DeskBridgeActionButton("刷新硬件读数", theme: theme, role: .secondary) {
                    state.loadDDCAdvancedState(for: display)
                }
                .controlSize(.mini)
            }

            DebouncedDisplaySlider(
                externalValue: ddcState.redGain,
                range: 0.0...1.0,
                step: 0.01,
                title: "红增益 (DDC)",
                titleWidth: 98,
                formatText: { "\(Int(($0 * 100).rounded()))%" },
                onPreview: { state.previewDDCValue(code: DDCController.vcpRedGain, value: $0, for: display) },
                onCommit: { v in state.commitDDCValue(code: DDCController.vcpRedGain, value: v, for: display) { $0.redGain = v } }
            )
            DebouncedDisplaySlider(
                externalValue: ddcState.greenGain,
                range: 0.0...1.0,
                step: 0.01,
                title: "绿增益 (DDC)",
                titleWidth: 98,
                formatText: { "\(Int(($0 * 100).rounded()))%" },
                onPreview: { state.previewDDCValue(code: DDCController.vcpGreenGain, value: $0, for: display) },
                onCommit: { v in state.commitDDCValue(code: DDCController.vcpGreenGain, value: v, for: display) { $0.greenGain = v } }
            )
            DebouncedDisplaySlider(
                externalValue: ddcState.blueGain,
                range: 0.0...1.0,
                step: 0.01,
                title: "蓝增益 (DDC)",
                titleWidth: 98,
                formatText: { "\(Int(($0 * 100).rounded()))%" },
                onPreview: { state.previewDDCValue(code: DDCController.vcpBlueGain, value: $0, for: display) },
                onCommit: { v in state.commitDDCValue(code: DDCController.vcpBlueGain, value: v, for: display) { $0.blueGain = v } }
            )

            DebouncedDisplaySlider(
                externalValue: ddcState.redBlackLevel,
                range: 0.0...1.0,
                step: 0.01,
                title: "红黑电平 (DDC)",
                titleWidth: 98,
                formatText: { "\(Int(($0 * 100).rounded()))%" },
                onPreview: { state.previewDDCValue(code: DDCController.vcpRedBlackLevel, value: $0, for: display) },
                onCommit: { v in state.commitDDCValue(code: DDCController.vcpRedBlackLevel, value: v, for: display) { $0.redBlackLevel = v } }
            )
            DebouncedDisplaySlider(
                externalValue: ddcState.greenBlackLevel,
                range: 0.0...1.0,
                step: 0.01,
                title: "绿黑电平 (DDC)",
                titleWidth: 98,
                formatText: { "\(Int(($0 * 100).rounded()))%" },
                onPreview: { state.previewDDCValue(code: DDCController.vcpGreenBlackLevel, value: $0, for: display) },
                onCommit: { v in state.commitDDCValue(code: DDCController.vcpGreenBlackLevel, value: v, for: display) { $0.greenBlackLevel = v } }
            )
            DebouncedDisplaySlider(
                externalValue: ddcState.blueBlackLevel,
                range: 0.0...1.0,
                step: 0.01,
                title: "蓝黑电平 (DDC)",
                titleWidth: 98,
                formatText: { "\(Int(($0 * 100).rounded()))%" },
                onPreview: { state.previewDDCValue(code: DDCController.vcpBlueBlackLevel, value: $0, for: display) },
                onCommit: { v in state.commitDDCValue(code: DDCController.vcpBlueBlackLevel, value: v, for: display) { $0.blueBlackLevel = v } }
            )

            Divider()

            Text("DDC 输入源切换（VCP 0x60）")
                .font(.caption.weight(.medium))
            DeskBridgeFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(DDCInputSourcePreset.defaults) { preset in
                    DeskBridgeActionButton(
                        preset.name,
                        theme: theme,
                        role: ddcState.currentInputSource == preset.value ? .primary : .secondary
                    ) {
                        state.selectDDCInputSource(preset.value, for: display)
                    }
                    .controlSize(.small)
                }
                ForEach(customInputs) { item in
                    DeskBridgeActionButton(
                        item.name,
                        theme: theme,
                        role: ddcState.currentInputSource == item.vcpValue ? .primary : .secondary
                    ) {
                        state.selectDDCInputSource(item.vcpValue, for: display)
                    }
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                TextField("自定义名称（如 HDMI 2）", text: $customInputName)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 160)
                TextField("VCP 值（如 0x11 或 17）", text: $customInputVCPHex)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 150)
                DeskBridgeActionButton("添加输入源", theme: theme, role: .secondary) {
                    let raw = customInputVCPHex.trimmingCharacters(in: .whitespacesAndNewlines)
                    let parsed: UInt16? = raw.lowercased().hasPrefix("0x")
                        ? UInt16(raw.dropFirst(2), radix: 16)
                        : UInt16(raw)
                    if let parsed {
                        state.addCustomInputSource(name: customInputName, vcpValue: parsed, for: display)
                        customInputName = ""
                        customInputVCPHex = ""
                    }
                }
                .controlSize(.small)
            }

            Divider()

            DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
                DeskBridgeActionButton("开启背光灯", theme: theme, role: .secondary) {
                    state.setDDCPowerMode(0x01, for: display)
                }
                .controlSize(.small)
                DeskBridgeActionButton("关闭背光灯", theme: theme, role: .secondary) {
                    state.setDDCPowerMode(0x04, for: display)
                }
                .controlSize(.small)
                DeskBridgeActionButton("关闭显示器", theme: theme, role: .secondary) {
                    state.setDDCPowerMode(0x05, for: display)
                }
                .controlSize(.small)
                DeskBridgeActionButton("显示出厂重置", theme: theme, role: .secondary) {
                    showDDCFactoryResetAlert = true
                }
                .controlSize(.small)
            }
        }
    }
}

/// 全宽胶囊丝滑滑块：支持任意位置点击即拖、1:1 实时跟手反馈与不丢尾包节流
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
