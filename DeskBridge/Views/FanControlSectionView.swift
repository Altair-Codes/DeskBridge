import SwiftUI

struct FanControlSectionView: View {
    @Environment(AppState.self) private var state
    @Environment(\.deskBridgeLayoutMetrics) private var metrics
    @State private var editingFanTarget: FanLiveStatus?
    @State private var presetToSaveName = ""
    @State private var showingSavePresetDialog = false

    var body: some View {
        let theme = state.resolvedTheme
        let snapshot = state.fanSnapshot

        DeskBridgeGlassContainer(theme: theme, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                headerToolbarCard(snapshot: snapshot, theme: theme)

                if let msg = state.fanMessage ?? snapshot.warningMessage {
                    DeskBridgeCard(theme: theme) {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                            Spacer()
                        }
                    }
                }

                if snapshot.capability.isMacBookAir {
                    macBookAirReadOnlyBanner(snapshot: snapshot, theme: theme)
                    sensorListCard(snapshot: snapshot, theme: theme, allowQuickBind: false)
                } else if !snapshot.capability.isFanControlSupported {
                    noFansReadOnlyBanner(snapshot: snapshot, theme: theme)
                    sensorListCard(snapshot: snapshot, theme: theme, allowQuickBind: false)
                } else {
                    if !snapshot.helperStatus.isReady {
                        helperAuthorizationBanner(snapshot: snapshot, theme: theme)
                    }

                    if metrics.widthClass == .compact {
                        VStack(alignment: .leading, spacing: 14) {
                            fanListCard(snapshot: snapshot, theme: theme)
                            sensorListCard(snapshot: snapshot, theme: theme, allowQuickBind: true)
                        }
                    } else {
                        HStack(alignment: .top, spacing: 14) {
                            fanListCard(snapshot: snapshot, theme: theme)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            sensorListCard(snapshot: snapshot, theme: theme, allowQuickBind: true)
                                .frame(width: 340, alignment: .topLeading)
                        }
                    }

                    optionsCard(theme: theme)
                }
            }
        }
        .sheet(item: $editingFanTarget) { fan in
            FanModeConfigSheet(
                fan: fan,
                sensors: state.fanSnapshot.sensors,
                theme: theme,
                helperReady: state.fanSnapshot.helperStatus.isReady,
                defaultStopBelowStart: state.configuration.fanControl.stopFansBelowStartTemp,
                onApply: { mode, applyToAll in
                    Task {
                        if mode.isManualOverride && !state.fanSnapshot.helperStatus.isReady {
                            await state.installFanHelper()
                        }
                        if !mode.isManualOverride || state.fanSnapshot.helperStatus.isReady {
                            state.setFanMode(mode, forFanIndex: fan.hardware.index, applyToAll: applyToAll)
                        }
                    }
                }
            )
        }
        .alert("保存为自定义预设", isPresented: $showingSavePresetDialog) {
            TextField("例如：编译静音 / 游戏降温", text: $presetToSaveName)
            Button("取消", role: .cancel) {
                presetToSaveName = ""
            }
            Button("保存") {
                state.saveCustomFanPreset(name: presetToSaveName)
                presetToSaveName = ""
            }
        } message: {
            Text("将当前所有风扇的控制策略保存为预设，可随时一键切换。")
        }
    }

    // MARK: - 顶部预设与机型信息栏

    private func headerToolbarCard(snapshot: FanThermalSnapshot, theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(snapshot.productName.isEmpty ? (snapshot.modelIdentifier.isEmpty ? "当前 Mac" : snapshot.modelIdentifier) : snapshot.productName)
                            .font(.headline)
                        if !snapshot.modelIdentifier.isEmpty {
                            DeskBridgeStatusBadge(text: snapshot.modelIdentifier, tint: .secondary, theme: theme)
                        }
                        if snapshot.capability.isMacBookAir {
                            DeskBridgeStatusBadge(text: "无风扇设计 · 仅监测", tint: .teal, theme: theme)
                        } else if snapshot.capability.isFanControlSupported {
                            DeskBridgeStatusBadge(
                                text: snapshot.helperStatus.badgeTitle,
                                tint: snapshot.helperStatus.isReady ? .green : .orange,
                                theme: theme
                            )
                        } else {
                            DeskBridgeStatusBadge(text: "未检测到风扇", tint: .secondary, theme: theme)
                        }
                    }
                    Text(headerSubtitle(snapshot: snapshot))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if snapshot.capability.isFanControlSupported {
                    HStack(spacing: 8) {
                        Text("当前预设:")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Picker(
                            "当前预设",
                            selection: Binding(
                                get: { state.configuration.fanControl.activePresetID },
                                set: { newID in
                                    Task {
                                        if newID != BuiltInFanPreset.auto.rawValue && !state.fanSnapshot.helperStatus.isReady {
                                            await state.installFanHelper()
                                        }
                                        if newID == BuiltInFanPreset.auto.rawValue || state.fanSnapshot.helperStatus.isReady {
                                            state.applyFanPreset(id: newID)
                                        }
                                    }
                                }
                            )
                        ) {
                            ForEach(BuiltInFanPreset.allCases) { preset in
                                Text(preset.title).tag(preset.rawValue)
                            }
                            if !state.configuration.fanControl.customPresets.isEmpty {
                                Divider()
                                ForEach(state.configuration.fanControl.customPresets) { custom in
                                    Text(custom.name).tag(custom.id)
                                }
                            }
                            if state.configuration.fanControl.activePresetID == FanControlPreference.customPresetSentinelID {
                                Divider()
                                Text("自定义…").tag(FanControlPreference.customPresetSentinelID)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 176)

                        Menu {
                            Button("保存当前策略为预设…") {
                                presetToSaveName = ""
                                showingSavePresetDialog = true
                            }
                            if !state.configuration.fanControl.customPresets.isEmpty {
                                Menu("删除自定义预设") {
                                    ForEach(state.configuration.fanControl.customPresets) { custom in
                                        Button("删除「\(custom.name)」", role: .destructive) {
                                            state.deleteCustomFanPreset(id: custom.id)
                                        }
                                    }
                                }
                            }
                            Divider()
                            Button("全部恢复系统自动") {
                                state.restoreAllFansToAuto()
                            }
                            Divider()
                            if state.fanSnapshot.helperStatus.isReady {
                                Button("卸载温控特权助手…", role: .destructive) {
                                    Task { await state.uninstallFanHelper() }
                                }
                            } else {
                                Button("安装温控特权助手…") {
                                    Task { await state.installFanHelper() }
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.title3)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                } else {
                    DeskBridgeActionButton("立即刷新", systemImage: "arrow.clockwise", theme: theme, role: .secondary) {
                        state.refreshFanTelemetry()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func headerSubtitle(snapshot: FanThermalSnapshot) -> String {
        let cpuText = snapshot.cpuAverageC.map { String(format: "CPU 均温 %.0f°C", $0.rounded()) } ?? "正在采集传感器"
        let gpuText = snapshot.gpuAverageC.map { String(format: " · GPU 均温 %.0f°C", $0.rounded()) } ?? ""
        return "\(cpuText)\(gpuText) · 共 \(snapshot.sensors.count) 个传感器"
    }

    // MARK: - MacBook Air / 无风扇提示横幅

    private func macBookAirReadOnlyBanner(snapshot: FanThermalSnapshot, theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            HStack(spacing: 12) {
                Image(systemName: "wind.snow")
                    .font(.title2)
                    .foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 4) {
                    Text("已检测到 \(snapshot.capability.modelDisplayName)（无风扇静音被动散热机型）")
                        .font(.subheadline.weight(.semibold))
                    Text("MacBook Air 未配备机械散热风扇，DeskBridge 已自动关闭转速控制且不会申请管理员权限，仅提供全机传感器温度实时监测。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    private func noFansReadOnlyBanner(snapshot: FanThermalSnapshot, theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            HStack(spacing: 12) {
                Image(systemName: "fanblades.slash")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前设备未检测到可控制的硬件风扇")
                        .font(.subheadline.weight(.semibold))
                    Text("仅显示只读传感器温度监测数据。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    private func helperAuthorizationBanner(snapshot: FanThermalSnapshot, theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            HStack(spacing: 12) {
                Image(systemName: "lock.shield")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(snapshot.helperStatus == .notInstalled ? "启用自定义风扇控制需要安装轻量特权助手" : "检测到旧版温控特权助手，建议更新")
                        .font(.subheadline.weight(.semibold))
                    Text("仅温度读取完全免授权；写入 AppleSMC 风扇转速需一次性管理员授权安装按需唤醒的 LaunchDaemon（空闲自动退出，内置退出与崩溃自动恢复系统控温看门狗）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                DeskBridgeActionButton(
                    state.fanBusy ? "正在授权…" : "授权并安装助手",
                    systemImage: "key.fill",
                    theme: theme,
                    role: .primary
                ) {
                    Task { await state.installFanHelper() }
                }
                .controlSize(.small)
                .disabled(state.fanBusy)
            }
        }
    }

    // MARK: - 左栏：风扇控制表（参考图一）

    private func fanListCard(snapshot: FanThermalSnapshot, theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("风扇")
                        .frame(width: 112, alignment: .leading)
                    Text("最低 / 当前 / 最大风扇速度")
                        .frame(maxWidth: .infinity, alignment: .center)
                    Text("控制策略")
                        .frame(width: 184, alignment: .trailing)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

                Divider()

                ForEach(Array(snapshot.fans.enumerated()), id: \.element.id) { idx, fan in
                    fanRow(fan: fan, index: idx, theme: theme)
                    if idx < snapshot.fans.count - 1 {
                        Divider().opacity(0.45)
                    }
                }

                Divider()

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("低于起转温度时关闭风扇（停转待机）")
                            .font(.subheadline.weight(.medium))
                        Text(
                            state.configuration.fanControl.stopFansBelowStartTemp
                                ? "当前：低于起转温度时不开启风扇（0 RPM 静音停转），达到后再以最低转速起步"
                                : "当前：低于起转温度时保持风扇开启（以最低转速持续运转）"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    Toggle(
                        "低于起转温度时关闭风扇",
                        isOn: Binding(
                            get: { state.configuration.fanControl.stopFansBelowStartTemp },
                            set: { state.setFanStopBelowStartTemp($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(.top, 2)
            }
        }
    }

    private func fanRow(fan: FanLiveStatus, index: Int, theme: ResolvedTheme) -> some View {
        let hw = fan.hardware
        let isAuto = !fan.mode.isManualOverride

        return HStack(spacing: 10) {
            HStack(spacing: 8) {
                let isStopped = hw.currentRPM < 50 && fan.isStandbyBelowStart
                Image(systemName: isStopped ? "fanblades.slash" : "fanblades.fill")
                    .font(.title3)
                    .foregroundStyle(isStopped ? Color.teal : (isAuto ? Color.secondary : Color.accentColor))
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(hw.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(fanStrategySubtitle(fan: fan))
                        .font(.caption2)
                        .foregroundStyle(
                            fan.safetyOverrideReason != nil
                                ? .orange
                                : (fan.isStandbyBelowStart ? .teal : .secondary)
                        )
                        .lineLimit(1)
                }
            }
            .frame(width: 112, alignment: .leading)

            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    Text("\(Int(hw.minRPM.rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("—")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text("\(Int(hw.currentRPM.rounded()))")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text("—")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text("\(Int(hw.maxRPM.rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: hw.clampedRatio)
                    .progressViewStyle(.linear)
                    .tint(fanBarTint(ratio: hw.clampedRatio, isManual: !isAuto))
                    .frame(maxWidth: 148)
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: 6) {
                DeskBridgeActionButton(
                    "自动",
                    theme: theme,
                    role: isAuto ? .primary : .secondary
                ) {
                    state.setFanMode(.auto, forFanIndex: hw.index, applyToAll: false)
                }
                .controlSize(.small)

                DeskBridgeActionButton(
                    customButtonTitle(mode: fan.mode),
                    theme: theme,
                    role: isAuto ? .secondary : .primary
                ) {
                    editingFanTarget = fan
                }
                .controlSize(.small)
                .frame(minWidth: 114, alignment: .trailing)
            }
            .frame(width: 184, alignment: .trailing)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .background(
            index.isMultiple(of: 2)
                ? Color.clear
                : Color(nsColor: .separatorColor).opacity(0.08),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    private func fanStrategySubtitle(fan: FanLiveStatus) -> String {
        if let reason = fan.safetyOverrideReason {
            return reason
        }
        switch fan.mode {
        case .auto:
            return fan.hardware.isHardwareManual ? "系统外接控管" : "macOS 自动控温"
        case .constant(let rpm):
            return "固定 \(Int(rpm.rounded())) RPM"
        case .sensorBased(_, let start, let max, let curve, _):
            if fan.isStandbyBelowStart {
                return "未达 \(Int(start.rounded()))°C · 已停转"
            }
            return "\(Int(start.rounded()))–\(Int(max.rounded()))°C · \(curve.shortTitle)"
        case .fullBlast:
            return "全速散热"
        }
    }

    private func customButtonTitle(mode: FanControlMode) -> String {
        switch mode {
        case .auto:
            return "自定义…"
        case .constant(let rpm):
            return "恒定 \(Int(rpm.rounded()))"
        case .sensorBased(let sensorID, _, _, _, _):
            return "基于 \(state.sensorDisplayName(for: sensorID))"
        case .fullBlast:
            return "全速模式"
        }
    }

    private func fanBarTint(ratio: Double, isManual: Bool) -> Color {
        if ratio > 0.8 { return .orange }
        if isManual { return .accentColor }
        return .teal
    }

    // MARK: - 右栏：传感器列表（参考图一）

    private func sensorListCard(snapshot: FanThermalSnapshot, theme: ResolvedTheme, allowQuickBind: Bool) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("传感器")
                    Spacer()
                    Text("温度 °C")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

                Divider()

                if snapshot.sensors.isEmpty {
                    Text("正在读取硬件温度传感器…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(snapshot.allSensorsGroupedBySection.enumerated()), id: \.offset) { sectionIdx, section in
                            if let title = section.title {
                                Text(title)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.top, sectionIdx > 0 ? 6 : 0)
                                    .padding(.horizontal, 4)
                            }
                            ForEach(Array(section.sensors.enumerated()), id: \.element.id) { idx, sensor in
                                sensorRow(sensor: sensor, isEven: idx.isMultiple(of: 2), allowQuickBind: allowQuickBind)
                            }
                        }
                    }
                }
            }
        }
    }

    private func sensorRow(sensor: TemperatureSensorReading, isEven: Bool, allowQuickBind: Bool) -> some View {
        let row = HStack(spacing: 8) {
            Image(systemName: sensorIconName(sensor.category))
                .font(.caption)
                .foregroundStyle(sensorIconTint(sensor.category))
                .frame(width: 16, alignment: .center)

            Text(sensor.name)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            Text(String(format: "%.0f", sensor.temperatureC.rounded()))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(temperatureColor(sensor.temperatureC))
        }
        .padding(.vertical, 3.5)
        .padding(.horizontal, 6)
        .background(
            isEven ? Color.clear : Color(nsColor: .separatorColor).opacity(0.08),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )

        if allowQuickBind, !state.fanSnapshot.fans.isEmpty {
            return AnyView(
                row.contextMenu {
                    ForEach(state.fanSnapshot.fans) { fan in
                        Button("用此传感器控制 \(fan.hardware.name)（55–85°C 渐进）") {
                            let mode = FanControlMode.sensorBased(
                                sensorID: sensor.id,
                                startTempC: 55,
                                maxTempC: 85,
                                curve: .progressive,
                                stopBelowStart: state.configuration.fanControl.stopFansBelowStartTemp
                            )
                            Task {
                                if !state.fanSnapshot.helperStatus.isReady {
                                    await state.installFanHelper()
                                }
                                if state.fanSnapshot.helperStatus.isReady {
                                    state.setFanMode(mode, forFanIndex: fan.hardware.index, applyToAll: false)
                                }
                            }
                        }
                    }
                }
            )
        }
        return AnyView(row)
    }

    private func sensorIconName(_ category: ThermalSensorCategory) -> String {
        switch category {
        case .wireless: return "wifi"
        case .battery: return "battery.100"
        case .cpu: return "cpu"
        case .gpu: return "square.stack.3d.up"
        case .power: return "bolt.fill"
        case .enclosure: return "laptopcomputer"
        case .storage: return "internaldrive"
        case .other: return "thermometer.medium"
        }
    }

    private func sensorIconTint(_ category: ThermalSensorCategory) -> Color {
        switch category {
        case .wireless: return .blue
        case .battery: return .green
        case .cpu: return .green
        case .gpu: return .teal
        case .power: return .orange
        case .enclosure: return .secondary
        case .storage: return .indigo
        case .other: return .secondary
        }
    }

    private func temperatureColor(_ celsius: Double) -> Color {
        if celsius >= 88 { return .red }
        if celsius >= 72 { return .orange }
        return .primary
    }

    // MARK: - 底部安全与菜单栏选项

    private func optionsCard(theme: ResolvedTheme) -> some View {
        DeskBridgeCard(theme: theme) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 18) {
                    Toggle(
                        "退出 DeskBridge 时恢复系统自动控温",
                        isOn: Binding(
                            get: { state.configuration.fanControl.restoreAutoOnQuit },
                            set: { state.setFanRestoreAutoOnQuit($0) }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Toggle(
                        "在菜单栏弹窗显示温度与风扇摘要",
                        isOn: Binding(
                            get: { state.configuration.fanControl.showInMenuBarPopover },
                            set: { state.setFanShowInMenuBar($0) }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Spacer()
                }

                Text("安全看门狗与护扇限幅：核心温度达到 98°C 或目标传感器连续失效时自动拉满散热；常规调速每周期平滑升降（提速 ≤200 RPM、降速 ≤150 RPM），避免转速骤跳伤扇；应用异常退出后 20 秒内由特权助手交还 macOS 控温。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 单风扇控制策略编辑弹窗

private struct FanModeConfigSheet: View {
    enum ModeTab: String, CaseIterable, Identifiable {
        case auto = "自动"
        case constant = "恒定转速"
        case sensorBased = "基于传感器温度"

        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss

    let fan: FanLiveStatus
    let sensors: [TemperatureSensorReading]
    let theme: ResolvedTheme
    let helperReady: Bool
    let onApply: (FanControlMode, Bool) -> Void

    @State private var selectedTab: ModeTab
    @State private var constantRPM: Double
    @State private var selectedSensorID: String
    @State private var startTempC: Double
    @State private var maxTempC: Double
    @State private var selectedCurve: FanCurveProfile
    @State private var stopBelowStart: Bool
    @State private var applyToAllFans = false

    init(
        fan: FanLiveStatus,
        sensors: [TemperatureSensorReading],
        theme: ResolvedTheme,
        helperReady: Bool,
        defaultStopBelowStart: Bool = true,
        onApply: @escaping (FanControlMode, Bool) -> Void
    ) {
        self.fan = fan
        self.sensors = sensors
        self.theme = theme
        self.helperReady = helperReady
        self.onApply = onApply

        let minRPM = fan.hardware.minRPM
        let maxRPM = max(minRPM, fan.hardware.maxRPM)
        let defaultSensor = sensors.first(where: { $0.id == ThermalSensorID.cpuAverage })?.id ?? sensors.first?.id ?? ThermalSensorID.cpuAverage

        switch fan.mode {
        case .auto:
            _selectedTab = State(initialValue: .sensorBased)
            _constantRPM = State(initialValue: ((minRPM + maxRPM) / 2.0).rounded())
            _selectedSensorID = State(initialValue: defaultSensor)
            _startTempC = State(initialValue: 55)
            _maxTempC = State(initialValue: 85)
            _selectedCurve = State(initialValue: .progressive)
            _stopBelowStart = State(initialValue: defaultStopBelowStart)
        case .constant(let rpm):
            _selectedTab = State(initialValue: .constant)
            _constantRPM = State(initialValue: min(max(rpm, minRPM), maxRPM))
            _selectedSensorID = State(initialValue: defaultSensor)
            _startTempC = State(initialValue: 55)
            _maxTempC = State(initialValue: 85)
            _selectedCurve = State(initialValue: .progressive)
            _stopBelowStart = State(initialValue: defaultStopBelowStart)
        case .fullBlast:
            _selectedTab = State(initialValue: .constant)
            _constantRPM = State(initialValue: maxRPM)
            _selectedSensorID = State(initialValue: defaultSensor)
            _startTempC = State(initialValue: 55)
            _maxTempC = State(initialValue: 85)
            _selectedCurve = State(initialValue: .progressive)
            _stopBelowStart = State(initialValue: defaultStopBelowStart)
        case .sensorBased(let sensorID, let start, let maxT, let curve, let stop):
            _selectedTab = State(initialValue: .sensorBased)
            _constantRPM = State(initialValue: ((minRPM + maxRPM) / 2.0).rounded())
            _selectedSensorID = State(initialValue: sensors.contains(where: { $0.id == sensorID }) ? sensorID : defaultSensor)
            _startTempC = State(initialValue: start)
            _maxTempC = State(initialValue: maxT)
            _selectedCurve = State(initialValue: curve)
            _stopBelowStart = State(initialValue: stop)
        }
    }

    var body: some View {
        let minRPM = fan.hardware.minRPM
        let maxRPM = max(minRPM + 1, fan.hardware.maxRPM)

        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("配置 \(fan.hardware.name) 控制策略", systemImage: "fanblades.fill")
                    .font(.title3.bold())
                Spacer()
                DeskBridgeStatusBadge(
                    text: "\(Int(minRPM.rounded())) – \(Int(maxRPM.rounded())) RPM",
                    tint: .secondary,
                    theme: theme
                )
            }

            Picker("控制方式", selection: $selectedTab) {
                ForEach(ModeTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            if selectedTab == .auto {
                Text("交由 macOS 原生 thermalmonitord 根据整机功耗与温度自动调节转速。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 16)
            } else if selectedTab == .constant {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("目标转速")
                        Spacer()
                        Text("\(Int(constantRPM.rounded())) RPM")
                            .font(.headline.monospacedDigit())
                    }
                    Slider(value: $constantRPM, in: minRPM...maxRPM, step: 50)

                    HStack(spacing: 8) {
                        DeskBridgeActionButton("最低 (\(Int(minRPM.rounded())))", theme: theme, role: .secondary) {
                            constantRPM = minRPM
                        }
                        .controlSize(.small)
                        DeskBridgeActionButton("半速 (\(Int(((minRPM + maxRPM) / 2).rounded())))", theme: theme, role: .secondary) {
                            constantRPM = ((minRPM + maxRPM) / 2).rounded()
                        }
                        .controlSize(.small)
                        DeskBridgeActionButton("全速 (\(Int(maxRPM.rounded())))", theme: theme, role: .secondary) {
                            constantRPM = maxRPM
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("绑定传感器")
                            .frame(width: 84, alignment: .leading)
                        Picker("传感器", selection: $selectedSensorID) {
                            ForEach(sensors) { sensor in
                                Text("\(sensor.name) (\(sensor.formattedTemperature))").tag(sensor.id)
                            }
                        }
                        .labelsHidden()
                    }

                    HStack {
                        Text("起转温度")
                            .frame(width: 84, alignment: .leading)
                        Slider(value: $startTempC, in: FanControlCurveMath.minStartTempC...FanControlCurveMath.maxStartTempC, step: 1)
                            .onChange(of: startTempC) { _, newValue in
                                if maxTempC < newValue + FanControlCurveMath.minTempSpanC {
                                    maxTempC = min(FanControlCurveMath.maxMaxTempC, newValue + FanControlCurveMath.minTempSpanC)
                                }
                            }
                        Text("\(Int(startTempC.rounded()))°C")
                            .font(.subheadline.monospacedDigit())
                            .frame(width: 44, alignment: .trailing)
                    }

                    HStack {
                        Text("满速温度")
                            .frame(width: 84, alignment: .leading)
                        Slider(value: $maxTempC, in: FanControlCurveMath.minMaxTempC...FanControlCurveMath.maxMaxTempC, step: 1)
                            .onChange(of: maxTempC) { _, newValue in
                                if startTempC > newValue - FanControlCurveMath.minTempSpanC {
                                    startTempC = max(FanControlCurveMath.minStartTempC, newValue - FanControlCurveMath.minTempSpanC)
                                }
                            }
                        Text("\(Int(maxTempC.rounded()))°C")
                            .font(.subheadline.monospacedDigit())
                            .frame(width: 44, alignment: .trailing)
                    }

                    HStack {
                        Text("提速曲线")
                            .frame(width: 84, alignment: .leading)
                        Picker("提速曲线", selection: $selectedCurve) {
                            ForEach(FanCurveProfile.allCases) { profile in
                                Text(profile.title).tag(profile)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    HStack {
                        Text("低温风扇")
                            .frame(width: 84, alignment: .leading)
                        Picker("低温风扇", selection: $stopBelowStart) {
                            Text("关闭（0 RPM 停转）").tag(true)
                            Text("开启（最低转速）").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    Text(
                        stopBelowStart
                            ? "低于 \(Int(startTempC.rounded()))°C 时不开启风扇（0 RPM 静音待机），达到后从最低转速（\(Int(minRPM.rounded())) RPM）平滑起步，回落至 \(Int((startTempC - FanControlCurveMath.stopHysteresisC).rounded()))°C 以下后自动停转。"
                            : "≤ \(Int(startTempC.rounded()))°C 时保持最低转速（\(Int(minRPM.rounded())) RPM），超过后逐渐平滑提速（单次限幅护扇）。"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    FanCurvePreviewCanvas(
                        startTempC: startTempC,
                        maxTempC: maxTempC,
                        minRPM: minRPM,
                        maxRPM: maxRPM,
                        curveProfile: selectedCurve,
                        stopBelowStart: stopBelowStart,
                        currentSensorTempC: sensors.first(where: { $0.id == selectedSensorID })?.temperatureC
                    )
                    .frame(height: 126)
                }
            }

            Toggle("同时应用到全部风扇", isOn: $applyToAllFans)
                .toggleStyle(.checkbox)

            if selectedTab != .auto && !helperReady {
                Text("应用非自动策略时将弹窗请求一次性管理员授权安装温控特权助手。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Spacer()
                DeskBridgeActionButton("取消", theme: theme, role: .secondary) {
                    dismiss()
                }
                DeskBridgeActionButton("应用", theme: theme, role: .primary) {
                    let mode: FanControlMode
                    switch selectedTab {
                    case .auto:
                        mode = .auto
                    case .constant:
                        mode = .constant(rpm: constantRPM.rounded())
                    case .sensorBased:
                        let norm = FanControlCurveMath.normalizeTempBounds(startTempC: startTempC, maxTempC: maxTempC)
                        mode = .sensorBased(sensorID: selectedSensorID, startTempC: norm.start, maxTempC: norm.max, curve: selectedCurve, stopBelowStart: stopBelowStart)
                    }
                    onApply(mode, applyToAllFans)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 496)
    }
}

private struct FanCurvePreviewCanvas: View {
    let startTempC: Double
    let maxTempC: Double
    let minRPM: Double
    let maxRPM: Double
    let curveProfile: FanCurveProfile
    let stopBelowStart: Bool
    let currentSensorTempC: Double?

    var body: some View {
        let norm = FanControlCurveMath.normalizeTempBounds(startTempC: startTempC, maxTempC: maxTempC)
        let xMin = 20.0
        let xMax = 110.0
        let yBottom = stopBelowStart ? 0.0 : minRPM
        let currentDecision: FanTargetDecision? = currentSensorTempC.map { cur in
            FanControlCurveMath.computeTargetRPM(
                mode: .sensorBased(sensorID: "", startTempC: norm.start, maxTempC: norm.max, curve: curveProfile, stopBelowStart: stopBelowStart),
                minRPM: minRPM,
                maxRPM: maxRPM,
                sensorTempC: cur,
                maxCoreTempC: cur,
                wasEngaged: false
            )
        }

        GeometryReader { _ in
            Canvas { context, size in
                let padL: CGFloat = 34
                let padR: CGFloat = 12
                let padT: CGFloat = 18
                let padB: CGFloat = 20
                let plotW = max(1, size.width - padL - padR)
                let plotH = max(1, size.height - padT - padB)

                func xPos(_ temp: Double) -> CGFloat {
                    let t = min(max((temp - xMin) / (xMax - xMin), 0), 1)
                    return padL + CGFloat(t) * plotW
                }

                func yPos(_ rpm: Double) -> CGFloat {
                    let span = max(1, maxRPM - yBottom)
                    let r = min(max((rpm - yBottom) / span, 0), 1)
                    return padT + plotH - CGFloat(r) * plotH
                }

                let box = CGRect(x: padL, y: padT, width: plotW, height: plotH)
                context.stroke(Path(box), with: .color(.secondary.opacity(0.25)), lineWidth: 1)

                if stopBelowStart {
                    var minRef = Path()
                    minRef.move(to: CGPoint(x: padL, y: yPos(minRPM)))
                    minRef.addLine(to: CGPoint(x: padL + plotW, y: yPos(minRPM)))
                    context.stroke(minRef, with: .color(.secondary.opacity(0.25)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                    var offSegment = Path()
                    offSegment.move(to: CGPoint(x: xPos(xMin), y: yPos(0)))
                    offSegment.addLine(to: CGPoint(x: xPos(norm.start), y: yPos(0)))
                    context.stroke(offSegment, with: .color(.teal.opacity(0.85)), style: StrokeStyle(lineWidth: 2.0, dash: [5, 3]))
                }

                var activeCurve = Path()
                if stopBelowStart {
                    activeCurve.move(to: CGPoint(x: xPos(norm.start), y: yPos(0)))
                    activeCurve.addLine(to: CGPoint(x: xPos(norm.start), y: yPos(minRPM)))
                } else {
                    activeCurve.move(to: CGPoint(x: xPos(xMin), y: yPos(minRPM)))
                    activeCurve.addLine(to: CGPoint(x: xPos(norm.start), y: yPos(minRPM)))
                }

                let steps = 28
                for step in 1...steps {
                    let frac = Double(step) / Double(steps)
                    let temp = norm.start + frac * (norm.max - norm.start)
                    let ratio = (curveProfile == .progressive) ? (frac * frac) : frac
                    let rpm = minRPM + ratio * (maxRPM - minRPM)
                    activeCurve.addLine(to: CGPoint(x: xPos(temp), y: yPos(rpm)))
                }

                activeCurve.addLine(to: CGPoint(x: xPos(xMax), y: yPos(maxRPM)))

                var fillPath = activeCurve
                fillPath.addLine(to: CGPoint(x: xPos(xMax), y: yPos(yBottom)))
                fillPath.addLine(to: CGPoint(x: stopBelowStart ? xPos(norm.start) : xPos(xMin), y: yPos(yBottom)))
                fillPath.closeSubpath()
                context.fill(fillPath, with: .color(.accentColor.opacity(0.10)))

                context.stroke(activeCurve, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))

                if let cur = currentSensorTempC, let decision = currentDecision {
                    let displayRPM = decision.targetRPM ?? 0
                    let cx = xPos(cur)
                    let cy = yPos(displayRPM)
                    let dotColor: Color = decision.isStandbyBelowStart ? .teal : .orange

                    var guide = Path()
                    guide.move(to: CGPoint(x: cx, y: padT))
                    guide.addLine(to: CGPoint(x: cx, y: padT + plotH))
                    context.stroke(guide, with: .color(dotColor.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    let dotRect = CGRect(x: cx - 4, y: cy - 4, width: 8, height: 8)
                    context.fill(Path(ellipseIn: dotRect), with: .color(dotColor))
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(stopBelowStart ? "0 RPM（停转）" : "最低 \(Int(minRPM.rounded()))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(stopBelowStart ? .teal : .secondary)
                    .padding(.leading, 4)
                    .padding(.bottom, 2)
            }
            .overlay(alignment: .topLeading) {
                Text("最高 \(Int(maxRPM.rounded()))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
                    .padding(.top, 2)
            }
            .overlay(alignment: .topTrailing) {
                if let cur = currentSensorTempC, let decision = currentDecision {
                    let text: String = {
                        if decision.isStandbyBelowStart {
                            return String(format: "当前 %.0f°C → 不开启风扇（0 RPM）", cur.rounded())
                        }
                        let targetRPM = decision.targetRPM ?? minRPM
                        if abs(targetRPM - minRPM) < 1.0 {
                            return String(format: "当前 %.0f°C → %d RPM（最低转速）", cur.rounded(), Int(targetRPM.rounded()))
                        }
                        return String(format: "当前 %.0f°C → 目标 %d RPM", cur.rounded(), Int(targetRPM.rounded()))
                    }()
                    let color: Color = decision.isStandbyBelowStart || abs((decision.targetRPM ?? minRPM) - minRPM) < 1.0 ? .teal : .orange
                    Text(text)
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(color)
                        .padding(.trailing, 6)
                        .padding(.top, 2)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Text("\(Int(norm.start.rounded()))°C → \(Int(norm.max.rounded()))°C")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 6)
                    .padding(.bottom, 2)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
