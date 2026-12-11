import SwiftUI

struct MouseSectionView: View {
    @Environment(AppState.self) private var state
    @State private var customBundleID = ""

    var body: some View {
        let theme = state.resolvedTheme

        DeskBridgeGlassContainer(theme: theme, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                mainToggleCard(theme: theme)
                directionCard(theme: theme)
                smoothScrollCard(theme: theme)
                excludedAppsCard(theme: theme)
            }
        }
        .onAppear {
            state.refreshAccessibilityPermission()
            state.refreshRunningApps()
        }
    }

    private func mainToggleCard(theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Toggle(
                        "启用外接鼠标独立滚轮控制",
                        isOn: Binding(
                            get: { state.configuration.mouseScroll.enabled },
                            set: { enabled in state.updateMouseScroll { $0.enabled = enabled } }
                        )
                    )
                    .font(.headline)

                    Spacer()

                    DeskBridgeStatusBadge(
                        text: state.mouseScrollActive ? "运行中" : (state.configuration.mouseScroll.enabled ? "等待授权" : "已关闭"),
                        tint: state.mouseScrollActive ? .green : (state.configuration.mouseScroll.enabled ? .orange : .secondary),
                        theme: theme
                    )
                }

                if !state.conflictingScrollApps.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("检测到 \(state.conflictingScrollApps.joined(separator: "、")) 正在运行。同时开启多个鼠标滚轮工具可能导致滚轮双重反转或卡顿，建议先退出其他滚轮工具或仅保留一个。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }

                if let msg = state.mouseMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text("自动区分外接鼠标（含高精度无级滚轮）与 Mac 触控板连续手势，完全保留触控板手势与 Cmd/Ctrl 缩放。鼠标引擎仅订阅滚轮事件，不涉及键盘事件。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
                    DeskBridgeStatusBadge(
                        text: state.accessibilityTrusted ? "辅助功能已授权" : "未授予辅助功能权限",
                        tint: state.accessibilityTrusted ? .teal : .orange,
                        theme: theme
                    )

                    DeskBridgeStatusBadge(
                        text: state.signingStatus.summaryText,
                        tint: state.signingStatus.preservesPermissionsAcrossUpdates ? .blue : .secondary,
                        theme: theme
                    )

                    if !state.accessibilityTrusted {
                        DeskBridgeActionButton("请求授权", theme: theme, role: .primary) {
                            state.requestAccessibilityPermission()
                        }
                        .controlSize(.small)

                        DeskBridgeActionButton("打开系统设置", theme: theme, role: .secondary) {
                            state.openAccessibilitySettings()
                        }
                        .controlSize(.small)

                        DeskBridgeActionButton("重置失效权限记录", theme: theme, role: .secondary) {
                            state.resetAccessibilityPermissionRecord()
                        }
                        .controlSize(.small)

                        DeskBridgeActionButton("重启 DeskBridge", theme: theme, role: .secondary) {
                            state.relaunchApplication()
                        }
                        .controlSize(.small)
                    }

                    DeskBridgeActionButton("刷新权限", systemImage: "arrow.clockwise", theme: theme, role: .secondary) {
                        state.refreshAccessibilityPermission()
                    }
                    .controlSize(.small)
                }

                if !state.accessibilityTrusted {
                    if !state.signingStatus.preservesPermissionsAcrossUpdates {
                        Text("提示：当前应用为临时签名（Ad-hoc），每次更新后旧授权哈希会失效。可运行项目脚本 ./scripts/setup-signing-cert.sh 配置持久签名证书；若系统设置开关已开启但仍未生效，请点击「重置失效权限记录」并重新勾选后「重启 DeskBridge」。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("提示：当前应用已启用持久证书签名，授权一次后今后更新将自动保留权限。若您刚从旧版临时签名升级且系统设置开关已开启但仍未生效，请点击一次「重置失效权限记录」并重新勾选。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func directionCard(theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                Text("滚轮方向与快捷键")
                    .font(.headline)

                Toggle(
                    "翻转鼠标垂直滚轮方向（传统 Windows 鼠标滚动习惯）",
                    isOn: Binding(
                        get: { state.configuration.mouseScroll.reverseVertical },
                        set: { value in state.updateMouseScroll { $0.reverseVertical = value } }
                    )
                )

                Toggle(
                    "翻转鼠标水平滚轮方向",
                    isOn: Binding(
                        get: { state.configuration.mouseScroll.reverseHorizontal },
                        set: { value in state.updateMouseScroll { $0.reverseHorizontal = value } }
                    )
                )

                Toggle(
                    "按住 Shift 滚动转为水平横向滚动",
                    isOn: Binding(
                        get: { state.configuration.mouseScroll.shiftHorizontalScroll },
                        set: { value in state.updateMouseScroll { $0.shiftHorizontalScroll = value } }
                    )
                )
            }
        }
    }

    private func smoothScrollCard(theme: ResolvedTheme) -> some View {
        let pref = state.configuration.mouseScroll

        return DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Toggle(
                        "开启按需平滑滚动（丝滑物理缓动）",
                        isOn: Binding(
                            get: { pref.smoothScrolling },
                            set: { value in state.updateMouseScroll { $0.smoothScrolling = value } }
                        )
                    )
                    .font(.headline)
                    Spacer()
                }

                if pref.smoothScrolling {
                    DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
                        Text("手感预设")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        DeskBridgeActionButton("细腻跟手", theme: theme, role: .secondary) {
                            state.updateMouseScroll {
                                $0.stepSize = 24
                                $0.smoothDurationMs = 170
                                $0.speedMultiplier = 1.0
                            }
                        }
                        .controlSize(.small)
                        DeskBridgeActionButton("均衡流畅", theme: theme, role: .secondary) {
                            state.updateMouseScroll {
                                $0.stepSize = 32
                                $0.smoothDurationMs = 220
                                $0.speedMultiplier = 1.0
                            }
                        }
                        .controlSize(.small)
                        DeskBridgeActionButton("长页面疾速", theme: theme, role: .secondary) {
                            state.updateMouseScroll {
                                $0.stepSize = 48
                                $0.smoothDurationMs = 290
                                $0.speedMultiplier = 1.4
                            }
                        }
                        .controlSize(.small)
                    }

                    HStack(spacing: 10) {
                        Text("单格步长")
                            .font(.subheadline)
                            .frame(width: 70, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { pref.stepSize },
                                set: { val in state.updateMouseScroll { $0.stepSize = val } }
                            ),
                            in: 12...96,
                            step: 2
                        )
                        Text("\(Int(pref.stepSize.rounded())) px")
                            .font(.caption.monospacedDigit())
                            .frame(width: 56, alignment: .trailing)
                    }

                    HStack(spacing: 10) {
                        Text("缓动时间")
                            .font(.subheadline)
                            .frame(width: 70, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { pref.smoothDurationMs },
                                set: { val in state.updateMouseScroll { $0.smoothDurationMs = val } }
                            ),
                            in: 100...450,
                            step: 10
                        )
                        Text("\(Int(pref.smoothDurationMs.rounded())) ms")
                            .font(.caption.monospacedDigit())
                            .frame(width: 56, alignment: .trailing)
                    }

                    HStack(spacing: 10) {
                        Text("速度倍率")
                            .font(.subheadline)
                            .frame(width: 70, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { pref.speedMultiplier },
                                set: { val in state.updateMouseScroll { $0.speedMultiplier = val } }
                            ),
                            in: 0.5...3.0,
                            step: 0.1
                        )
                        Text(String(format: "%.1f×", pref.speedMultiplier))
                            .font(.caption.monospacedDigit())
                            .frame(width: 56, alignment: .trailing)
                    }

                    Text("静止不滚动时渲染定时器自动完全休眠，保持 0% 空闲 CPU 占用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func excludedAppsCard(theme: ResolvedTheme) -> some View {
        let excluded = state.configuration.mouseScroll.excludedBundleIDs

        return DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("应用例外列表（命中时不处理滚轮）")
                        .font(.headline)
                    Spacer()
                    if !state.runningApps.isEmpty {
                        Menu("从运行中应用添加") {
                            ForEach(state.runningApps, id: \.bundleID) { app in
                                Button("\(app.name) (\(app.bundleID))") {
                                    state.addExcludedApp(bundleID: app.bundleID)
                                }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }

                HStack(spacing: 8) {
                    TextField("输入 Bundle ID（例如 com.apple.Terminal）", text: $customBundleID)
                        .textFieldStyle(.roundedBorder)
                    DeskBridgeActionButton("添加", theme: theme, role: .secondary) {
                        state.addExcludedApp(bundleID: customBundleID)
                        customBundleID = ""
                    }
                    .controlSize(.small)
                    .disabled(customBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if excluded.isEmpty {
                    Text("暂无例外应用，所有应用的鼠标滚轮均按上述规则处理。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(excluded, id: \.self) { bundleID in
                        HStack {
                            Text(bundleID)
                                .font(.caption.monospaced())
                            Spacer()
                            Button("移除") {
                                state.removeExcludedApp(bundleID: bundleID)
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.red)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }
}
