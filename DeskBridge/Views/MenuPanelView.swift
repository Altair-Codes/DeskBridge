import AppKit
import SwiftUI

struct MenuPanelView: View {
    @Environment(AppState.self) private var state
    var onOpenSettings: () -> Void = {}
    @State private var confirmingWindows = false

    var body: some View {
        let theme = state.resolvedTheme

        DeskBridgeGlassContainer(theme: theme, spacing: 4) {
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
                footerRow(theme: theme)
            }
            .padding(14)
            .frame(width: 356, alignment: .leading)
            .background(theme == .classic ? Color(nsColor: .windowBackgroundColor) : .clear)
        }
        .onAppear { state.setMenuPopoverOpen(true) }
        .onDisappear { state.setMenuPopoverOpen(false) }
        .alert("启用 Mac 键位布局？", isPresented: $confirmingWindows) {
            Button("取消", role: .cancel) {}
            Button("启用") { state.applyWindowsKeyboard() }
        } message: {
            Text("物理 Alt 将变为 Command，物理 Win 将变为 Option，Ctrl 保持 Control。可随时暂停并恢复。")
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
                        tint: display.brightnessMode == .software ? .orange : .green,
                        theme: theme
                    )
                    .fixedSize()
                }

                DebouncedDisplaySlider(
                    externalValue: display.brightness,
                    range: (display.brightnessMode == .software ? ColorTemperatureMath.minSoftwareBrightness : 0.0)...1.0,
                    leadingIcon: "sun.max.fill",
                    valueWidth: 36,
                    formatText: { "\(Int(($0 * 100).rounded()))%" },
                    onPreview: { state.previewBrightness($0, for: display) },
                    onCommit: { state.setBrightness($0, for: display) }
                )

                HStack(spacing: 8) {
                    if !display.refreshOptions.isEmpty {
                        Menu {
                            ForEach(display.refreshOptions) { option in
                                Button {
                                    state.setRefreshRate(option.refreshRate, for: display)
                                } label: {
                                    if abs(option.refreshRate - display.refreshRate) < 0.5 {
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

                    Spacer()

                    quickHiDPIControl(display: display, theme: theme)
                }

                Text("当前：\(display.resolutionSummary)\(display.isCurrentlyHiDPI ? " · HiDPI" : " · LoDPI")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func quickHiDPIControl(display: DisplayInfo, theme: ResolvedTheme) -> some View {
        switch display.hiDPIEvaluation.status {
        case .builtInRetina:
            DeskBridgeStatusBadge(text: "原生 Retina", tint: .teal, theme: theme)
        case .usableNativeActive:
            HStack(spacing: 6) {
                DeskBridgeStatusBadge(text: "原生 HiDPI", tint: .teal, theme: theme)
                if display.canRestoreNativeLoDPI {
                    DeskBridgeActionButton("恢复 LoDPI", theme: theme, role: .secondary) {
                        state.restoreNativeLoDPI(for: display)
                    }
                    .controlSize(.small)
                }
            }
        case .usableNativeAvailable:
            if let preset = display.hiDPIEvaluation.usableNativePresets.first {
                DeskBridgeActionButton("开启 \(preset.logicalWidth)×\(preset.logicalHeight) HiDPI", theme: theme, role: .secondary) {
                    state.applyHiDPIPreset(preset, for: display)
                }
                .controlSize(.small)
            }
        case .needsOverrideInjection:
            if display.overrideStatus.isInstalledByDeskBridge {
                DeskBridgeStatusBadge(text: "待重插/重启生效", tint: .orange, theme: theme)
            } else {
                DeskBridgeActionButton("去主控台开启 HiDPI…", theme: theme, role: .secondary) {
                    state.selection = .displays
                    onOpenSettings()
                }
                .controlSize(.small)
            }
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
                        text: state.mappingActive ? "Mac 布局" : state.hasRecovery ? "待恢复" : "原样",
                        tint: state.mappingActive ? .blue : .secondary,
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
                    } else {
                        DeskBridgeActionButton("启用 Mac 键位布局", theme: theme, role: .primary) {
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
