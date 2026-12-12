import AppKit
import SwiftUI

struct MenuPanelView: View {
    @Environment(AppState.self) private var state
    var onOpenSettings: () -> Void = {}
    @State private var confirmingWindows = false

    var body: some View {
        let theme = state.resolvedTheme
        let screenWidth = NSScreen.main?.visibleFrame.width ?? 1440
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 900
        let popoverWidth: CGFloat = min(max((screenWidth * 0.24).rounded(), 348), 388)
        let maxPopoverHeight: CGFloat = max(420, (screenHeight * 0.78).rounded())

        DeskBridgeGlassContainer(theme: theme, spacing: 4) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    headerRow(theme: theme)

                    if state.displays.count > 1 {
                        displayPicker(theme: theme)
                    }

                    if let display = state.selectedDisplay {
                        displayQuickCard(display: display, theme: theme)
                    } else {
                        DeskBridgeCard(theme: theme) {
                            Text("未检测到在线显示器")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    keyboardQuickCard(theme: theme)
                    mouseQuickCard(theme: theme)
                    if state.configuration.fanControl.showInMenuBarPopover {
                        fanQuickCard(theme: theme)
                    }
                    footerRow(theme: theme)
                }
                .padding(14)
                .frame(width: popoverWidth, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: popoverWidth)
            .frame(maxHeight: maxPopoverHeight)
            .background(theme == .classic ? Color(nsColor: .windowBackgroundColor) : .clear)
        }
        .onAppear { state.setMenuPopoverOpen(true) }
        .onDisappear { state.setMenuPopoverOpen(false) }
        .alert("启用外接键盘单键映射？", isPresented: $confirmingWindows) {
            Button("取消", role: .cancel) {}
            Button("启用") { state.applySingleKeyMappings() }
        } message: {
            Text("将向外接键盘写入 \(state.enabledSingleKeyRuleCount) 条自定义单键映射，内置键盘保持原样，可随时暂停并恢复。")
        }
    }

    private func headerRow(theme: ResolvedTheme) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "display.2")
                .foregroundStyle(.tint)
            Text("DeskBridge")
                .font(.headline)
            Spacer()
            if let release = state.availableRelease {
                DeskBridgeStatusBadge(text: "新版本 \(release.tagName)", tint: .orange, theme: theme)
            }
            DeskBridgeStatusBadge(
                text: theme.title,
                tint: theme == .liquidGlass ? .blue : .secondary,
                theme: theme
            )
        }
    }

    private func displayPicker(theme: ResolvedTheme) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(state.displays) { item in
                    let isSelected = item.id == state.selectedDisplay?.id
                    DeskBridgeActionButton(
                        item.name,
                        systemImage: item.isBuiltIn ? "laptopcomputer" : "display",
                        theme: theme,
                        role: isSelected ? .primary : .secondary
                    ) {
                        state.selectDisplay(item.id)
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func displayQuickCard(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(display.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    DeskBridgeStatusBadge(
                        text: display.roleBadgeTitle,
                        tint: display.arrangementRole == .mirrored ? .purple : (display.isBuiltIn ? .indigo : .blue),
                        theme: theme
                    )
                    .fixedSize()
                    DeskBridgeStatusBadge(
                        text: display.brightnessMode.badgeTitle,
                        tint: display.brightnessMode == .software ? .orange : (display.brightnessMode == .combined ? .teal : .green),
                        theme: theme
                    )
                    .fixedSize()
                }

                SmoothCapsuleSlider(
                    externalValue: display.brightness,
                    range: (display.brightnessMode == .software ? ColorTemperatureMath.minSoftwareBrightness : 0.0)...1.0,
                    leadingIcon: "sun.max.fill",
                    valueWidth: 38,
                    formatText: { "\(Int(($0 * 100).rounded()))%" },
                    onPreview: { state.previewBrightness($0, for: display) },
                    onCommit: { state.setBrightness($0, for: display) }
                )

                HStack(spacing: 8) {
                    if !display.refreshOptions.isEmpty {
                        Menu {
                            ForEach(display.refreshOptions) { option in
                                Button {
                                    state.setRefreshOption(option, for: display)
                                } label: {
                                    let isSelected = (option.modeNumber != nil)
                                        ? (abs(option.refreshRate - display.refreshRate) < 0.5 && option.isVariable == display.currentIsVariableRefresh)
                                        : (abs(option.refreshRate - display.refreshRate) < 0.5)
                                    if isSelected {
                                        Label(option.label, systemImage: "checkmark")
                                    } else {
                                        Text(option.label)
                                    }
                                }
                            }
                        } label: {
                            Label(
                                display.refreshRate > 0 ? String(format: "%.0f Hz", display.refreshRate.rounded()) : "刷新率",
                                systemImage: "arrow.trianglehead.2.clockwise"
                            )
                            .font(.caption)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }

                    Button {
                        state.updateEyeCare { $0.enabled.toggle() }
                    } label: {
                        Label(
                            state.configuration.eyeCare.enabled ? "护眼开" : "护眼",
                            systemImage: state.configuration.eyeCare.enabled ? "eye.fill" : "eye"
                        )
                        .font(.caption)
                        .foregroundStyle(state.configuration.eyeCare.enabled ? Color.orange : Color.secondary)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    quickHiDPIControl(display: display, theme: theme)
                }

                let colorTag = state.activeColorSourceByDisplay[display.id]?.badgeTitle
                Text("当前：\(display.resolutionSummary)\(display.isCurrentlyHiDPI ? " · HiDPI" : " · LoDPI")\(colorTag.map { " · \($0)" } ?? "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func quickHiDPIControl(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        if display.isBuiltIn {
            DeskBridgeStatusBadge(text: "原生 Retina", tint: .teal, theme: theme)
        } else if display.isCurrentlyHiDPI {
            HStack(spacing: 6) {
                DeskBridgeStatusBadge(text: "原生 HiDPI", tint: .teal, theme: theme)
                if display.canRestoreNativeLoDPI {
                    DeskBridgeActionButton("恢复 LoDPI", theme: theme, role: .secondary) {
                        state.restoreNativeLoDPI(for: display)
                    }
                    .controlSize(.small)
                    .disabled(state.isApplyingDisplayAction)
                }
            }
        } else {
            DeskBridgeActionButton("原分辨率开启 HiDPI", theme: theme, role: .primary) {
                Task { await state.enableInPlaceNativeHiDPI(for: display) }
            }
            .controlSize(.small)
            .disabled(state.isApplyingDisplayAction)
        }
    }

    private func keyboardQuickCard(theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(state.selectedDevice?.name ?? "未选择外接键盘", systemImage: "keyboard")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    DeskBridgeStatusBadge(
                        text: state.mappingActive ? "Mac 布局" : (state.isSingleKeyAutoApplyWaitingForDevice ? "等待键盘" : (state.hasRecovery ? "待恢复" : "原样")),
                        tint: (state.mappingActive || state.isSingleKeyAutoApplyWaitingForDevice) ? .blue : .secondary,
                        theme: theme
                    )
                }

                HStack {
                    if state.hasRecovery, !state.isRecoveryDeviceOnline {
                        DeskBridgeActionButton("清除离线恢复记录", theme: theme, role: .primary) {
                            state.discardOfflineRecovery()
                        }
                        .controlSize(.small)
                    } else if state.mappingActive || state.hasRecovery {
                        DeskBridgeActionButton("暂停并恢复映射", theme: theme, role: .secondary) {
                            state.restoreKeyboardMapping()
                        }
                        .controlSize(.small)
                        .disabled(state.mappingBusy)
                    } else if state.isSingleKeyAutoApplyWaitingForDevice {
                        DeskBridgeActionButton("取消自动启用", theme: theme, role: .secondary) {
                            state.disableRememberedSingleKeyMapping()
                        }
                        .controlSize(.small)
                    } else {
                        DeskBridgeActionButton("启用单键映射", theme: theme, role: .primary) {
                            confirmingWindows = true
                        }
                        .controlSize(.small)
                        .disabled(!state.canApplyKeyboard)
                    }
                    Spacer()
                }
            }
        }
    }

    private func mouseQuickCard(theme: ResolvedTheme) -> some View {
        let pref = state.configuration.mouseScroll

        return DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("外接鼠标滚轮", systemImage: "computermouse")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    DeskBridgeStatusBadge(
                        text: state.mouseScrollActive ? (pref.smoothScrolling ? "反向 · 平滑" : "已反向") : (pref.enabled ? "待授权" : "原样"),
                        tint: state.mouseScrollActive ? .green : (pref.enabled ? .orange : .secondary),
                        theme: theme
                    )
                }

                HStack(spacing: 12) {
                    Toggle(
                        "独立反向",
                        isOn: Binding(
                            get: { pref.enabled && pref.reverseVertical },
                            set: { on in
                                state.updateMouseScroll {
                                    $0.enabled = on
                                    if on { $0.reverseVertical = true }
                                }
                            }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Toggle(
                        "平滑滚动",
                        isOn: Binding(
                            get: { pref.smoothScrolling },
                            set: { on in state.updateMouseScroll { $0.smoothScrolling = on } }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!pref.enabled)

                    Spacer()
                }
            }
        }
    }

    private func fanQuickCard(theme: ResolvedTheme) -> some View {
        let snapshot = state.fanSnapshot
        let cpuText = snapshot.cpuAverageC.map { String(format: "%.0f°C", $0.rounded()) } ?? "--"
        let rpmSummary: String = {
            if snapshot.capability.isMacBookAir {
                return "Air 仅监测"
            }
            if snapshot.fans.isEmpty {
                return "无风扇"
            }
            if snapshot.fans.allSatisfy({ $0.hardware.currentRPM < 50 }) {
                return "0 RPM 停转"
            }
            return snapshot.fans.map { "\(Int($0.hardware.currentRPM.rounded())) RPM" }.joined(separator: " / ")
        }()

        return DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("温控风扇", systemImage: "fanblades")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    DeskBridgeStatusBadge(
                        text: "CPU \(cpuText)",
                        tint: (snapshot.cpuAverageC ?? 0) >= 80 ? .orange : .teal,
                        theme: theme
                    )
                    DeskBridgeStatusBadge(
                        text: rpmSummary,
                        tint: snapshot.capability.isMacBookAir ? .secondary : .blue,
                        theme: theme
                    )
                }

                if snapshot.capability.isFanControlSupported {
                    HStack {
                        Text("预设策略")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Menu {
                            ForEach(BuiltInFanPreset.allCases) { preset in
                                Button {
                                    Task {
                                        if preset != .auto && !state.fanSnapshot.helperStatus.isReady {
                                            await state.installFanHelper()
                                        }
                                        if preset == .auto || state.fanSnapshot.helperStatus.isReady {
                                            state.applyFanPreset(id: preset.rawValue)
                                        }
                                    }
                                } label: {
                                    if state.configuration.fanControl.activePresetID == preset.rawValue {
                                        Label(preset.title, systemImage: "checkmark")
                                    } else {
                                        Text(preset.title)
                                    }
                                }
                            }
                        } label: {
                            Label(currentFanPresetTitle(), systemImage: "chevron.up.chevron.down")
                                .font(.caption)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }
            }
        }
    }

    private func currentFanPresetTitle() -> String {
        let activeID = state.configuration.fanControl.activePresetID
        if let builtIn = BuiltInFanPreset(rawValue: activeID) {
            return builtIn.title
        }
        if let custom = state.configuration.fanControl.customPresets.first(where: { $0.id == activeID }) {
            return custom.name
        }
        return "自定义"
    }

    private func footerRow(theme: ResolvedTheme) -> some View {
        HStack {
            DeskBridgeActionButton("打开主控台…", systemImage: "slider.horizontal.3", theme: theme, role: .secondary) {
                onOpenSettings()
            }
            .controlSize(.small)

            Spacer()

            Button("退出 DeskBridge") {
                if state.prepareForTermination() {
                    NSApp.terminate(nil)
                }
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }
}
