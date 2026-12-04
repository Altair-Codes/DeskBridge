import SwiftUI

struct KeyboardSectionView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let theme = state.resolvedTheme

        DeskBridgeGlassContainer(theme: theme, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                DeskBridgeCard(theme: theme) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Mac 键位布局")
                                .font(.headline)
                            Spacer()
                            DeskBridgeStatusBadge(
                                text: state.keyboardStatus,
                                tint: state.mappingActive ? .blue : state.hasRecovery ? .orange : .secondary,
                                theme: theme
                            )
                        }

                        HStack(spacing: 10) {
                            keyMappingChip(from: "物理 Ctrl", to: "Control ⌃", theme: theme)
                            keyMappingChip(from: "物理 Win", to: "Option ⌥", theme: theme)
                            keyMappingChip(from: "物理 Alt", to: "Command ⌘", theme: theme)
                        }

                        LabeledContent("目标键盘", value: state.selectedDevice?.name ?? "未选择")
                            .font(.subheadline)

                        if state.hasRecovery, !state.isRecoveryDeviceOnline, let rec = state.recoveryDevice {
                            Text("检测到旧的离线设备恢复记录（Vendor: \(hex(rec.vendorID))  Product: \(hex(rec.productID))  Location: \(hex(rec.locationID))）。该设备当前未连接，且断开或重启后系统已自动失效；请先清除该记录或直接选择下方新键盘。")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Text(state.mappingReason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 10) {
                            if state.hasRecovery, !state.isRecoveryDeviceOnline {
                                DeskBridgeActionButton("清除离线恢复记录", theme: theme, role: .primary) {
                                    state.discardOfflineRecovery()
                                }
                                DeskBridgeActionButton("尝试恢复", theme: theme, role: .secondary) {
                                    state.restoreKeyboardMapping()
                                }
                                .disabled(state.mappingBusy)
                            } else if state.mappingActive || state.hasRecovery {
                                DeskBridgeActionButton("暂停并恢复映射", theme: theme, role: .secondary) {
                                    state.restoreKeyboardMapping()
                                }
                                .disabled(state.mappingBusy)
                            } else {
                                DeskBridgeActionButton("启用 Mac 键位布局", theme: theme, role: .primary) {
                                    state.confirmingWindowsInSettings = true
                                }
                                .disabled(!state.canApplyKeyboard)
                            }

                            DeskBridgeActionButton("刷新设备", systemImage: "arrow.clockwise", theme: theme, role: .secondary) {
                                state.refreshDevices()
                            }
                        }
                    }
                }

                DeskBridgeCard(theme: theme) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("已发现的键盘设备")
                            .font(.headline)

                        if state.devices.isEmpty {
                            Text("未发现键盘设备")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(state.devices.enumerated()), id: \.element.id) { index, device in
                                if index > 0 { Divider() }
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(device.name)
                                            .font(.subheadline.weight(.semibold))
                                        Text("\(device.transport) · \(deviceTransportLabel(device))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text("Vendor: \(hex(device.vendorID))  Product: \(hex(device.productID))  Location: \(hex(device.locationID))")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                    }
                                    Spacer()
                                    if state.selectedDevice?.id == device.id {
                                        DeskBridgeStatusBadge(text: "已选择", tint: .blue, theme: theme)
                                    } else if device.matchingIdentity != nil {
                                        DeskBridgeActionButton("选择", theme: theme, role: .secondary) {
                                            state.selectDevice(device)
                                        }
                                        .controlSize(.small)
                                        .disabled(state.mappingActive || (state.hasRecovery && state.isRecoveryDeviceOnline))
                                    } else {
                                        DeskBridgeStatusBadge(text: "不可映射", tint: .secondary, theme: theme)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }

                        Text("设备缺少唯一标识或无法确认外接时，不允许选择用于映射，以防误改内置键盘。2.4G 接收器可能显示为 USB。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func keyMappingChip(from: String, to: String, theme: ResolvedTheme) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(from)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("→ \(to)")
                .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(theme == .liquidGlass ? 0.06 : 0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func deviceTransportLabel(_ device: KeyboardDevice) -> String {
        if device.builtIn == true { return "内置" }
        if device.builtIn == false { return "外接" }
        if device.transport.localizedCaseInsensitiveContains("bluetooth") { return "蓝牙外接" }
        if device.matchingIdentity != nil && device.transport.caseInsensitiveCompare("USB") == .orderedSame {
            return "USB 外接"
        }
        return "内置状态未知"
    }

    private func hex(_ value: Int?) -> String {
        value.map { String(format: "0x%04X", $0) } ?? "不可用"
    }
}
