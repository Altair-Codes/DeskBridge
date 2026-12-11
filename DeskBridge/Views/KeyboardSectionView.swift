import AppKit
import SwiftUI

struct KeyboardSectionView: View {
    @Environment(AppState.self) private var state

    // 单键编辑状态
    @State private var singleKeyEditorExpanded = false
    @State private var newSingleSourceUsage: UInt64 = 0x39
    @State private var newSingleDestinationUsage: UInt64 = 0x29
    @State private var singleKeyError: String?

    // 组合快捷键编辑状态
    @State private var newShortcutName = ""
    @State private var newShortcutSource = KeyCombo(keyCode: 0x08, modifiers: .control)
    @State private var newShortcutDestination = KeyCombo(keyCode: 0x08, modifiers: .command)
    @State private var shortcutAddError: String?
    @State private var shortcutListError: String?
    @State private var excludedAppsExpanded = false
    @State private var customExcludedBundleID = ""
    @State private var isRecordingSource = false
    @State private var isRecordingDestination = false
    @State private var captureSession = KeyCaptureSession()

    var body: some View {
        let theme = state.resolvedTheme

        DeskBridgeGlassContainer(theme: theme, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                singleKeyMappingCard(theme: theme)
                shortcutMappingCard(theme: theme)
                devicesCard(theme: theme)
            }
        }
        .onAppear {
            state.refreshAccessibilityPermission()
            state.refreshRunningApps()
        }
        .onDisappear {
            stopAnyRecording()
        }
    }

    // MARK: - 1. 外接键盘单键映射（设备级 hidutil）

    private func singleKeyMappingCard(theme: ResolvedTheme) -> some View {
        let rules = state.configuration.singleKeyMappings
        let activeRules = rules.filter(\.enabled)

        return DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("外接键盘单键映射")
                        .font(.headline)
                    Spacer()
                    DeskBridgeStatusBadge(
                        text: state.keyboardStatus,
                        tint: (state.mappingActive || state.isSingleKeyAutoApplyWaitingForDevice) ? .blue : state.hasRecovery ? .orange : .secondary,
                        theme: theme
                    )
                }

                if activeRules.isEmpty {
                    Text("当前没有启用的单键规则；展开下方列表添加或导入预设。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 175), spacing: 8)],
                        spacing: 8
                    ) {
                        ForEach(activeRules) { rule in
                            keyMappingChip(
                                from: "物理 \(HIDKeyCatalog.shortLabel(for: rule.sourceUsage))",
                                to: HIDKeyCatalog.shortLabel(for: rule.destinationUsage),
                                theme: theme
                            )
                        }
                    }
                }

                LabeledContent("目标键盘", value: state.selectedDevice?.name ?? "未选择")
                    .font(.subheadline)

                Toggle(
                    "启动 / 重启软件或开机时自动启用单键映射",
                    isOn: Binding(
                        get: { state.configuration.singleKeyMappingEnabled },
                        set: { state.setRememberedSingleKeyAutoStart($0) }
                    )
                )
                .font(.subheadline)

                Text("开启后即使重启 DeskBridge、重插 USB 接收器或开机重登，都会自动追踪同一把键盘并秒级恢复键位。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if state.hasRecovery, !state.isRecoveryDeviceOnline, let rec = state.recoveryDevice {
                    Text("检测到旧的离线设备恢复记录（Vendor: \(hex(rec.vendorID))  Product: \(hex(rec.productID))  Location: \(hex(rec.locationID))）。该设备当前未连接，且断开或重启后系统已自动失效；请先清除该记录或直接选择下方新键盘。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text(state.mappingReason)
                        .font(.caption)
                        .foregroundStyle(state.activeSingleKeyValidation.errorMessage != nil ? .orange : .secondary)
                }

                DeskBridgeFlowLayout(spacing: 10, lineSpacing: 8) {
                    if state.hasRecovery, !state.isRecoveryDeviceOnline {
                        DeskBridgeActionButton("清除离线恢复记录", theme: theme, role: .primary) {
                            state.discardOfflineRecovery()
                        }
                        if state.isSingleKeyAutoApplyWaitingForDevice {
                            DeskBridgeActionButton("取消自动启用", theme: theme, role: .secondary) {
                                state.disableRememberedSingleKeyMapping()
                            }
                        } else {
                            DeskBridgeActionButton("尝试恢复", theme: theme, role: .secondary) {
                                state.restoreKeyboardMapping()
                            }
                            .disabled(state.mappingBusy)
                        }
                    } else if state.mappingActive || state.hasRecovery {
                        if state.hasPendingSingleKeyChanges {
                            DeskBridgeActionButton("重新应用键位", theme: theme, role: .primary) {
                                state.reapplySingleKeyMappings()
                            }
                            .disabled(state.mappingBusy || state.activeSingleKeyValidation.errorMessage != nil)
                        }
                        DeskBridgeActionButton("暂停并恢复映射", theme: theme, role: .secondary) {
                            state.restoreKeyboardMapping()
                        }
                        .disabled(state.mappingBusy)
                    } else if state.isSingleKeyAutoApplyWaitingForDevice {
                        DeskBridgeActionButton("取消自动启用", theme: theme, role: .secondary) {
                            state.disableRememberedSingleKeyMapping()
                        }
                    } else {
                        DeskBridgeActionButton("启用单键映射", theme: theme, role: .primary) {
                            state.confirmingWindowsInSettings = true
                        }
                        .disabled(!state.canApplyKeyboard)
                    }

                    DeskBridgeActionButton("刷新设备", systemImage: "arrow.clockwise", theme: theme, role: .secondary) {
                        state.refreshDevices()
                    }
                }

                Divider()

                DisclosureGroup(
                    "自定义单键规则（共 \(rules.count) 条，已启用 \(activeRules.count) 条 · 无需辅助功能权限）",
                    isExpanded: $singleKeyEditorExpanded
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Menu("快捷预设") {
                                ForEach(SingleKeyPreset.allCases) { preset in
                                    Button(preset.title) {
                                        singleKeyError = nil
                                        state.applySingleKeyPreset(preset)
                                    }
                                }
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()

                            Spacer()

                            Text("通过 macOS hidutil 按设备 ID 隔离写入，绝不修改内置键盘。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 4)

                        if rules.isEmpty {
                            Text("暂无单键规则，可从上方「快捷预设」一键恢复或手动添加。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(rules) { rule in
                                HStack(spacing: 8) {
                                    Toggle(
                                        "",
                                        isOn: Binding(
                                            get: { rule.enabled },
                                            set: { enabled in
                                                singleKeyError = nil
                                                state.toggleSingleKeyRule(id: rule.id, enabled: enabled)
                                            }
                                        )
                                    )
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)

                                    Text(HIDKeyCatalog.label(for: rule.sourceUsage))
                                        .font(.subheadline)
                                    Text("→")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    Text(HIDKeyCatalog.label(for: rule.destinationUsage))
                                        .font(.subheadline.weight(.semibold))

                                    Spacer()

                                    Button {
                                        singleKeyError = nil
                                        state.removeSingleKeyRule(id: rule.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption)
                                            .foregroundStyle(.red)
                                    }
                                    .buttonStyle(.plain)
                                    .help("删除此单键规则")
                                }
                                .padding(.vertical, 2)
                            }
                        }

                        HStack(spacing: 8) {
                            Picker("来源", selection: $newSingleSourceUsage) {
                                ForEach(HIDKeyCatalog.options) { opt in
                                    Text("\(opt.category) · \(opt.label)").tag(opt.usage)
                                }
                            }
                            .labelsHidden()
                            .frame(minWidth: 165)

                            Text("→")
                                .foregroundStyle(.secondary)

                            Picker("目标", selection: $newSingleDestinationUsage) {
                                ForEach(HIDKeyCatalog.options) { opt in
                                    Text("\(opt.category) · \(opt.label)").tag(opt.usage)
                                }
                            }
                            .labelsHidden()
                            .frame(minWidth: 165)

                            DeskBridgeActionButton("添加", theme: theme, role: .secondary) {
                                singleKeyError = state.addSingleKeyRule(
                                    sourceUsage: newSingleSourceUsage,
                                    destinationUsage: newSingleDestinationUsage
                                )
                            }
                            .controlSize(.small)
                        }

                        if let singleKeyError {
                            Text(singleKeyError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .font(.subheadline.weight(.medium))
            }
        }
    }

    // MARK: - 2. 自定义组合按键映射（按需 CGEventTap）

    private func shortcutMappingCard(theme: ResolvedTheme) -> some View {
        let pref = state.configuration.shortcutMapping

        return DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Toggle(
                        "启用自定义组合按键映射",
                        isOn: Binding(
                            get: { pref.enabled },
                            set: { enabled in state.updateShortcutMapping { $0.enabled = enabled } }
                        )
                    )
                    .font(.headline)

                    Spacer()

                    DeskBridgeStatusBadge(
                        text: state.shortcutStatusText,
                        tint: shortcutBadgeTint,
                        theme: theme
                    )
                }

                if let msg = state.shortcutMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(msg.hasPrefix("已导入") ? Color.accentColor : Color.orange)
                } else {
                    Text("支持多修饰组合键与单键输出（如 ⌃C → ⌘C、Home → ⌘←、⌥H → ←）。关闭或无启用规则时零键盘监听，所有匹配仅在本地执行。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // 辅助功能权限条（与鼠标滚轮模块共用同一权限）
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

                // 生效范围切换
                HStack(spacing: 10) {
                    Text("生效范围")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Picker(
                        "生效范围",
                        selection: Binding(
                            get: { pref.scope },
                            set: { newScope in
                                state.updateShortcutMapping { $0.scope = newScope }
                            }
                        )
                    ) {
                        ForEach(ShortcutActivationScope.allCases) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                // 常用预设一键导入
                VStack(alignment: .leading, spacing: 6) {
                    Text("常用预设一键导入")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(ShortcutPresetPack.allCases) { pack in
                            DeskBridgeActionButton(pack.shortTitle, systemImage: "plus.circle", theme: theme, role: .secondary) {
                                shortcutAddError = nil
                                shortcutListError = nil
                                state.importShortcutPresetPack(pack)
                            }
                            .controlSize(.small)
                        }
                    }
                }

                Divider()

                // 添加自定义组合键规则表单
                VStack(alignment: .leading, spacing: 10) {
                    Text("添加组合按键规则")
                        .font(.subheadline.weight(.semibold))

                    HStack(alignment: .top, spacing: 10) {
                        ShortcutComboEditor(
                            title: "来源按键（触发）",
                            combo: $newShortcutSource,
                            allowBareKey: false,
                            isRecording: isRecordingSource,
                            theme: theme,
                            onToggleRecord: { toggleRecording(forSource: true) }
                        )

                        Text("→")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 28)

                        ShortcutComboEditor(
                            title: "目标按键（输出）",
                            combo: $newShortcutDestination,
                            allowBareKey: true,
                            isRecording: isRecordingDestination,
                            theme: theme,
                            onToggleRecord: { toggleRecording(forSource: false) }
                        )
                    }

                    HStack(spacing: 8) {
                        TextField("规则备注（可选，例如：复制 / 跳至行首）", text: $newShortcutName)
                            .textFieldStyle(.roundedBorder)

                        DeskBridgeActionButton("添加规则", systemImage: "plus", theme: theme, role: .primary) {
                            stopAnyRecording()
                            shortcutListError = nil
                            shortcutAddError = state.addShortcutRule(
                                name: newShortcutName,
                                source: newShortcutSource,
                                destination: newShortcutDestination
                            )
                            if shortcutAddError == nil {
                                newShortcutName = ""
                            }
                        }
                    }

                    if let shortcutAddError {
                        Text(shortcutAddError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Divider()

                // 已配置组合键规则列表
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("已配置的组合键规则（\(pref.rules.count) 条，启用 \(state.shortcutEnabledRuleCount) 条）")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if !pref.rules.isEmpty {
                            Button("清空全部") {
                                shortcutListError = nil
                                state.clearShortcutRules()
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.red)
                        }
                    }

                    if let shortcutListError {
                        Text(shortcutListError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    if pref.rules.isEmpty {
                        Text("暂无组合快捷键规则，可点击上方「常用预设」导入或自行录制添加。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(pref.rules.enumerated()), id: \.element.id) { index, rule in
                            if index > 0 { Divider() }
                            HStack(spacing: 10) {
                                Toggle(
                                    "",
                                    isOn: Binding(
                                        get: { rule.enabled },
                                        set: { enabled in
                                            shortcutListError = state.toggleShortcutRule(id: rule.id, enabled: enabled)
                                        }
                                    )
                                )
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)

                                comboPill(rule.source.displayText, theme: theme)
                                Text("→")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                comboPill(rule.destination.displayText, highlighted: true, theme: theme)

                                Text(rule.name)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)

                                Spacer()

                                Button {
                                    shortcutListError = nil
                                    state.removeShortcutRule(id: rule.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                                .help("删除规则")
                            }
                            .opacity(rule.enabled ? 1.0 : 0.55)
                            .padding(.vertical, 2)
                        }
                    }
                }

                Divider()

                // 应用例外列表（例如终端/IDE）
                DisclosureGroup(
                    "应用例外列表（已排除 \(pref.excludedBundleIDs.count) 个应用，命中时不重映射）",
                    isExpanded: $excludedAppsExpanded
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        DeskBridgeFlowLayout(spacing: 8, lineSpacing: 8) {
                            DeskBridgeActionButton("跳过常见终端 (Terminal / iTerm2)", theme: theme, role: .secondary) {
                                state.addCommonTerminalExclusionsForShortcuts()
                            }
                            .controlSize(.small)

                            if !state.runningApps.isEmpty {
                                Menu("从运行中应用添加") {
                                    ForEach(state.runningApps, id: \.bundleID) { app in
                                        Button("\(app.name) (\(app.bundleID))") {
                                            state.addShortcutExcludedApp(bundleID: app.bundleID)
                                        }
                                    }
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            }
                        }
                        .padding(.top, 4)

                        HStack(spacing: 8) {
                            TextField("输入 Bundle ID（例如 com.apple.Terminal）", text: $customExcludedBundleID)
                                .textFieldStyle(.roundedBorder)
                            DeskBridgeActionButton("添加", theme: theme, role: .secondary) {
                                state.addShortcutExcludedApp(bundleID: customExcludedBundleID)
                                customExcludedBundleID = ""
                            }
                            .controlSize(.small)
                            .disabled(customExcludedBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if pref.excludedBundleIDs.isEmpty {
                            Text("暂无例外应用，所有应用的组合按键均按上述规则处理。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(pref.excludedBundleIDs, id: \.self) { bundleID in
                                HStack {
                                    Text(bundleID)
                                        .font(.caption.monospaced())
                                    Spacer()
                                    Button("移除") {
                                        state.removeShortcutExcludedApp(bundleID: bundleID)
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
                .font(.subheadline.weight(.medium))
            }
        }
    }

    // MARK: - 3. 已发现的键盘设备

    private func devicesCard(theme: ResolvedTheme) -> some View {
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

    // MARK: - 录制控制与辅助样式

    private func toggleRecording(forSource: Bool) {
        let alreadyRecording = forSource ? isRecordingSource : isRecordingDestination
        if alreadyRecording {
            stopAnyRecording()
            return
        }

        stopAnyRecording()
        if forSource {
            isRecordingSource = true
        } else {
            isRecordingDestination = true
        }
        state.setShortcutRecordingSuspended(true)

        captureSession.start { captured in
            state.setShortcutRecordingSuspended(false)
            isRecordingSource = false
            isRecordingDestination = false
            guard let captured else { return }

            if forSource {
                if captured.isValidSource {
                    newShortcutSource = captured
                    shortcutAddError = nil
                } else {
                    shortcutAddError = "来源键必须包含修饰键（⌃ ⌥ ⇧ ⌘），或使用 Home / End / PgUp / PgDn / Delete ⌦ / F1–F20。"
                }
            } else {
                newShortcutDestination = captured
                shortcutAddError = nil
            }
        }
    }

    private func stopAnyRecording() {
        captureSession.stop()
        if isRecordingSource || isRecordingDestination {
            isRecordingSource = false
            isRecordingDestination = false
        }
        state.setShortcutRecordingSuspended(false)
    }

    private var shortcutBadgeTint: Color {
        let pref = state.configuration.shortcutMapping
        if !pref.enabled || state.shortcutEnabledRuleCount == 0 {
            return .secondary
        }
        if pref.scope == .onlyWhenExternalKeyboardConnected && !state.isExternalKeyboardOnlineForShortcuts {
            return .blue
        }
        if !state.accessibilityTrusted {
            return .orange
        }
        return state.shortcutMappingActive ? .green : .secondary
    }

    private func comboPill(_ text: String, highlighted: Bool = false, theme: ResolvedTheme) -> some View {
        Text(text)
            .font(.caption.monospaced().weight(.semibold))
            .foregroundStyle(highlighted ? Color.accentColor : Color.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                (highlighted ? Color.accentColor : Color.primary).opacity(theme == .liquidGlass ? 0.10 : 0.07),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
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

// MARK: - 组合键编辑器（支持按键录制 + 修饰键胶囊 + 按键下拉选择）

private struct ShortcutComboEditor: View {
    let title: String
    @Binding var combo: KeyCombo
    let allowBareKey: Bool
    let isRecording: Bool
    let theme: ResolvedTheme
    let onToggleRecord: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Text(isRecording ? "请按下组合键..." : combo.displayText)
                    .font(.subheadline.monospaced().weight(.semibold))
                    .foregroundStyle(isRecording ? Color.orange : Color.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        (isRecording ? Color.orange : Color.primary).opacity(theme == .liquidGlass ? 0.08 : 0.05),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(isRecording ? Color.orange.opacity(0.65) : Color.clear, lineWidth: 1)
                    )

                DeskBridgeActionButton(
                    isRecording ? "取消" : "录制",
                    systemImage: isRecording ? "xmark" : "record.circle",
                    theme: theme,
                    role: isRecording ? .primary : .secondary
                ) {
                    onToggleRecord()
                }
                .controlSize(.small)
            }

            HStack(spacing: 6) {
                modifierChip("⌃", flag: .control)
                modifierChip("⌥", flag: .option)
                modifierChip("⇧", flag: .shift)
                modifierChip("⌘", flag: .command)

                Picker("主键", selection: $combo.keyCode) {
                    ForEach(VirtualKeyCatalog.options) { option in
                        if allowBareKey || !combo.modifiers.isEmpty || VirtualKeyCatalog.isStandaloneTriggerAllowed(option.keyCode) {
                            Text("\(option.label) (\(option.category))").tag(option.keyCode)
                        } else {
                            Text("\(option.label) (\(option.category) · 需修饰键)").tag(option.keyCode)
                        }
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(theme == .liquidGlass ? 0.045 : 0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func modifierChip(_ symbol: String, flag: ShortcutModifier) -> some View {
        let active = combo.modifiers.contains(flag)
        return Button {
            if active {
                combo.modifiers.remove(flag)
            } else {
                combo.modifiers.insert(flag)
            }
        } label: {
            Text(symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? Color.white : Color.primary)
                .frame(width: 24, height: 22)
                .background(
                    active ? Color.accentColor : Color.primary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 窗口内本地按键录制会话（捕获并吞掉按键事件，防止触发 ⌘W 等窗口快捷键）

@MainActor
private final class KeyCaptureSession {
    private var monitor: Any?

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func start(onCapture: @escaping @MainActor (KeyCombo?) -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            let keyCode = event.keyCode
            if VirtualKeyCatalog.isModifierKeyCode(keyCode) {
                return nil
            }
            var mods: ShortcutModifier = []
            let flags = event.modifierFlags
            if flags.contains(.control) { mods.insert(.control) }
            if flags.contains(.option) { mods.insert(.option) }
            if flags.contains(.shift) { mods.insert(.shift) }
            if flags.contains(.command) { mods.insert(.command) }

            let captured = KeyCombo(keyCode: keyCode, modifiers: mods)
            self?.stop()
            onCapture(captured)
            return nil
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
