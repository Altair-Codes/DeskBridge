import SwiftUI

struct OverviewSectionView: View {
    @Environment(AppState.self) private var state
    @Environment(\.deskBridgeLayoutMetrics) private var metrics

    var body: some View {
        let theme = state.resolvedTheme
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: metrics.sectionSpacing, alignment: .top),
            count: max(1, metrics.overviewColumns)
        )

        DeskBridgeGlassContainer(theme: theme, spacing: metrics.sectionSpacing) {
            VStack(alignment: .leading, spacing: metrics.sectionSpacing) {
                if let release = state.availableRelease {
                    DeskBridgeCard(theme: theme) {
                        DeskBridgeFlowLayout(spacing: 10, lineSpacing: 8) {
                            Label("发现 DeskBridge 新版本 \(release.tagName)", systemImage: "arrow.down.circle.fill")
                                .font(.headline)
                                .foregroundStyle(.orange)
                            DeskBridgeActionButton("前往更新", theme: theme, role: .primary) {
                                state.selection = .settings
                            }
                            .controlSize(.small)
                        }
                    }
                }

                LazyVGrid(columns: columns, alignment: .leading, spacing: metrics.sectionSpacing) {
                    displaySummaryCard(theme: theme)
                    keyboardSummaryCard(theme: theme)
                    mouseSummaryCard(theme: theme)
                    fanSummaryCard(theme: theme)
                    systemFootprintCard(theme: theme)
                }
            }
        }
    }

    private func displaySummaryCard(theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("显示器", systemImage: "display")
                        .font(.headline)
                    Spacer()
                    DeskBridgeStatusBadge(text: "\(state.displays.count) 台在线", tint: .blue, theme: theme)
                }

                if state.displays.isEmpty {
                    Text("未检测到显示器")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.displays) { display in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(display.name)
                                    .font(.subheadline.weight(.medium))
                                Text("\(display.roleBadgeTitle) · \(display.resolutionSummary)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            DeskBridgeStatusBadge(
                                text: display.isCurrentlyHiDPI ? "原生 HiDPI" : "LoDPI",
                                tint: display.isCurrentlyHiDPI ? .teal : .secondary,
                                theme: theme
                            )
                        }
                    }
                }

                HStack {
                    Spacer()
                    DeskBridgeActionButton("进入显示器控制", theme: theme, role: .secondary) {
                        state.selection = .displays
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func keyboardSummaryCard(theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("键盘映射", systemImage: "keyboard")
                        .font(.headline)
                    Spacer()
                    DeskBridgeStatusBadge(
                        text: state.keyboardStatus,
                        tint: (state.mappingActive || state.isSingleKeyAutoApplyWaitingForDevice) ? .blue : state.hasRecovery ? .orange : .secondary,
                        theme: theme
                    )
                }

                LabeledContent("目标键盘", value: state.selectedDevice?.name ?? "未选择")
                    .font(.subheadline)
                Text(state.mappingReason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("组合快捷键：\(state.shortcutStatusText)（\(state.shortcutEnabledRuleCount) 条已启用）")
                    .font(.caption)
                    .foregroundStyle(state.shortcutMappingActive ? .green : .secondary)

                DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
                    if state.hasRecovery, !state.isRecoveryDeviceOnline {
                        DeskBridgeActionButton("清除离线记录", theme: theme, role: .primary) {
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
                            state.confirmingWindowsInSettings = true
                        }
                        .controlSize(.small)
                        .disabled(!state.canApplyKeyboard)
                    }

                    DeskBridgeActionButton("设备列表", theme: theme, role: .secondary) {
                        state.selection = .keyboard
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func mouseSummaryCard(theme: ResolvedTheme) -> some View {
        let pref = state.configuration.mouseScroll

        return DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("鼠标滚轮", systemImage: "computermouse")
                        .font(.headline)
                    Spacer()
                    DeskBridgeStatusBadge(
                        text: state.mouseScrollActive ? "运行中" : (pref.enabled ? "待授权" : "已关闭"),
                        tint: state.mouseScrollActive ? .green : (pref.enabled ? .orange : .secondary),
                        theme: theme
                    )
                }

                Text("方向：\(pref.reverseVertical ? "已翻转外接鼠标（保留触控板）" : "系统默认") · 平滑：\(pref.smoothScrolling ? "按需物理缓动" : "关闭")")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Toggle(
                        "启用",
                        isOn: Binding(
                            get: { pref.enabled },
                            set: { enabled in state.updateMouseScroll { $0.enabled = enabled } }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Spacer()

                    DeskBridgeActionButton("进入鼠标设置", theme: theme, role: .secondary) {
                        state.selection = .mouse
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func fanSummaryCard(theme: ResolvedTheme) -> some View {
        let snapshot = state.fanSnapshot

        return DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("温控与风扇", systemImage: "fanblades")
                        .font(.headline)
                    Spacer()
                    if snapshot.capability.isMacBookAir {
                        DeskBridgeStatusBadge(text: "Air 只读监测", tint: .teal, theme: theme)
                    } else if snapshot.capability.isFanControlSupported {
                        let anyManual = state.configuration.fanControl.hasAnyActiveManualMode(fanCount: snapshot.fans.count)
                        DeskBridgeStatusBadge(
                            text: anyManual ? "自定义温控中" : "系统自动",
                            tint: anyManual ? .blue : .green,
                            theme: theme
                        )
                    } else {
                        DeskBridgeStatusBadge(text: "无风扇", tint: .secondary, theme: theme)
                    }
                }

                let cpuLine = snapshot.cpuAverageC.map { String(format: "CPU 均温 %.0f°C", $0.rounded()) } ?? "CPU 温度采样中"
                let fanLine: String = {
                    if snapshot.capability.isMacBookAir {
                        return "无风扇机型，自动禁用转速控制"
                    }
                    if snapshot.fans.isEmpty {
                        return "未检测到机械风扇"
                    }
                    return snapshot.fans.map {
                        let rpm = Int($0.hardware.currentRPM.rounded())
                        return rpm < 50 ? "\($0.hardware.name) 停转 (0 RPM)" : "\($0.hardware.name) \(rpm) RPM"
                    }.joined(separator: " · ")
                }()

                Text("\(cpuLine) · \(fanLine)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                HStack {
                    Spacer()
                    DeskBridgeActionButton("进入温控风扇", theme: theme, role: .secondary) {
                        state.selection = .fans
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func systemFootprintCard(theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("低占用事件驱动", systemImage: "bolt.shield")
                        .font(.headline)
                    Spacer()
                    DeskBridgeStatusBadge(
                        text: String(format: "%.1f MB · 预算 < %.0f MB", state.memoryFootprintMB, AppState.memoryBudgetLimitMB),
                        tint: state.isWithinMemoryBudget ? .green : .red,
                        theme: theme
                    )
                }

                Text("无轮询定时器，空闲 0% CPU；关闭此窗口自动释放可重建缓存。版本：v\(state.currentAppVersion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Spacer()
                    DeskBridgeActionButton("重新检测", systemImage: "arrow.clockwise", theme: theme, role: .secondary) {
                        state.refreshAll()
                        state.sampleMemoryFootprint()
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}
