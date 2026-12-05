import AppKit
import CoreGraphics
import Darwin
import Foundation
import Observation
import ServiceManagement

enum SectionID: String, CaseIterable, Identifiable {
    case overview = "概览"
    case displays = "显示器"
    case keyboard = "键盘"
    case mouse = "鼠标"
    case settings = "设置"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .displays: return "display"
        case .keyboard: return "keyboard"
        case .mouse: return "computermouse"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
@Observable
final class AppState {
    static let memoryBudgetLimitMB: Double = 100.0

    var selection: SectionID? = .overview
    var isSidebarVisible = true
    var devices: [KeyboardDevice] = []
    var displays: [DisplayInfo] = []
    var selectedDisplayID: CGDirectDisplayID?
    var colorProfilesByDisplay: [CGDirectDisplayID: [ColorProfileOption]] = [:]

    var configuration = Configuration()
    var errorMessage: String?
    var displayMessage: String?
    var isApplyingDisplayAction = false
    var loginStatus = "未检查"
    var showingOnboarding = false
    var confirmingWindowsInSettings = false
    var mappingActive = false
    var mappingBusy = false
    var mappingMessage: String?
    var appliedSingleKeyMappings: [KeyMapping] = []
    private(set) var hasRecovery = false
    private(set) var recoveryDevice: DeviceIdentity?
    var shortcutMappingActive = false
    var shortcutMessage: String?
    var memoryFootprintMB: Double = 0

    // 鼠标滚轮状态
    var accessibilityTrusted = MouseScrollController.hasAccessibilityPermission()
    var mouseScrollActive = false
    var mouseMessage: String?
    var runningApps: [(name: String, bundleID: String)] = []

    // 热更新状态
    var isCheckingUpdate = false
    var isDownloadingUpdate = false
    var downloadProgress: Double = 0
    var updateStatusMessage = "尚未检查更新"
    var availableRelease: ReleaseInfo?
    var stagedUpdateAppURL: URL?

    private var isSettingsWindowOpen = false
    private var isMenuPopoverOpen = false

    private let journal: FileMappingJournalStore
    private let transaction: MappingTransaction
    private let store: ConfigurationStore
    private var configurationWritable = true
    private var wakeObserver: NSObjectProtocol?

    @ObservationIgnored private var deviceManager: KeyboardDeviceManager?
    @ObservationIgnored private var displayManager: DisplayManager?
    @ObservationIgnored private let mouseController = MouseScrollController()
    @ObservationIgnored private let shortcutController = KeyboardShortcutController()
    @ObservationIgnored private let updater = AppUpdater()
    @ObservationIgnored private let hiDPIConfirmationPanel = HiDPIConfirmationPanelController()
    @ObservationIgnored private var pendingSaveWorkItem: DispatchWorkItem?
    @ObservationIgnored private var loadingColorProfileDisplayIDs = Set<CGDirectDisplayID>()
    @ObservationIgnored private var autoApplyBlockedDevice: DeviceIdentity?
    @ObservationIgnored var onIconVisibilityChanged: ((_ showMenuBarIcon: Bool, _ showDockIcon: Bool) -> Void)?

    init() {
        URLCache.shared.memoryCapacity = 0
        URLCache.shared.diskCapacity = 0
        URLCache.shared.removeAllCachedResponses()
        LegacyMigration.migrateWinlayDataIfNeeded()

        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        store = ConfigurationStore(url: root.appendingPathComponent("DeskBridge/configuration.json"))
        let journalStore = FileMappingJournalStore(url: root.appendingPathComponent("DeskBridge/mapping-journal.json"))
        journal = journalStore
        transaction = MappingTransaction(backend: HIDMappingBackend(), journal: journalStore)

        do {
            configuration = try store.load()
        } catch {
            errorMessage = "配置读取失败，已停止覆盖原文件：\(error.localizedDescription)"
            configurationWritable = false
        }

        showingOnboarding = !configuration.onboardingComplete
        refreshRecoveryState()

        deviceManager = KeyboardDeviceManager { [weak self] in
            Task { @MainActor in
                self?.refreshDevices()
            }
        }

        displayManager = DisplayManager { [weak self] topologyChanged in
            Task { @MainActor in
                self?.refreshDisplays(probeDDC: topologyChanged)
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.autoApplyBlockedDevice = nil
                self.refreshAll()
                if self.configuration.singleKeyMappingEnabled {
                    try? await Task.sleep(for: .milliseconds(500))
                    self.refreshDevices()
                    self.reconcileRememberedSingleKeyMappingIfNeeded()
                }
            }
        }

        refreshAll()
        if configuration.singleKeyMappingEnabled {
            reconcileRememberedSingleKeyMappingIfNeeded()
        } else {
            recoverOnStart()
        }
        syncMouseController()
        syncShortcutController()
        sampleMemoryFootprint()

        if configuration.update.autoCheckOnLaunch {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                await self?.checkForUpdates(silentIfUpToDate: true)
            }
        }
    }

    var currentAppVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
    }

    var resolvedTheme: ResolvedTheme {
        AppTheme.resolve(configuration.themePreference)
    }

    var isWithinMemoryBudget: Bool {
        memoryFootprintMB < Self.memoryBudgetLimitMB
    }

    var selectedDevice: KeyboardDevice? {
        guard let target = configuration.selectedDevice else { return nil }
        return devices.first { $0.matchingIdentity == target }
    }

    var isRecoveryDeviceOnline: Bool {
        guard let recoveryDevice else { return false }
        return devices.contains { $0.matchingIdentity == recoveryDevice }
    }

    var selectedDisplay: DisplayInfo? {
        if let selectedDisplayID, let match = displays.first(where: { $0.id == selectedDisplayID }) {
            return match
        }
        return displays.first
    }

    var isExternalKeyboardOnlineForShortcuts: Bool {
        if configuration.selectedDevice != nil {
            return selectedDevice != nil
        }
        return devices.contains { $0.matchingIdentity != nil }
    }

    var activeSingleKeyValidation: SingleKeyValidationResult {
        SingleKeyMappingEngine.resolve(rules: configuration.singleKeyMappings)
    }

    var enabledSingleKeyRuleCount: Int {
        configuration.singleKeyMappings.filter(\.enabled).count
    }

    var hasPendingSingleKeyChanges: Bool {
        mappingActive && !SingleKeyMappingEngine.isMatchingApplied(
            rules: configuration.singleKeyMappings,
            applied: appliedSingleKeyMappings
        )
    }

    var shortcutEnabledRuleCount: Int {
        configuration.shortcutMapping.rules.filter(\.enabled).count
    }

    var shortcutStatusText: String {
        let pref = configuration.shortcutMapping
        if !pref.enabled { return "已关闭" }
        if shortcutEnabledRuleCount == 0 { return "无启用规则" }
        if pref.scope == .onlyWhenExternalKeyboardConnected && !isExternalKeyboardOnlineForShortcuts {
            return "待机（外接键盘离线）"
        }
        if !accessibilityTrusted { return "等待授权" }
        return shortcutMappingActive ? "运行中" : "未激活"
    }

    var isSingleKeyAutoApplyWaitingForDevice: Bool {
        configuration.singleKeyMappingEnabled && !mappingActive && selectedDevice == nil
    }

    var keyboardStatus: String {
        if errorMessage != nil { return "异常" }
        if mappingActive { return "已应用（待按键验证）" }
        if isSingleKeyAutoApplyWaitingForDevice { return "等待键盘连接" }
        if hasRecovery { return "恢复待处理" }
        if devices.isEmpty { return "未检测到键盘" }
        if devices.allSatisfy({ $0.builtIn == true }) { return "未连接外接键盘" }
        return "已暂停"
    }

    var mappingReason: String {
        if let mappingMessage { return mappingMessage }
        if let validationError = activeSingleKeyValidation.errorMessage {
            return validationError
        }
        if hasPendingSingleKeyChanges {
            return "单键规则已修改，点击「重新应用键位」立即写入设备。"
        }
        if mappingActive {
            return "已向目标设备写入 \(appliedSingleKeyMappings.count) 条单键映射并记住开启状态（重启、唤醒或重连后自动应用）；内置键盘不受影响。"
        }
        if isSingleKeyAutoApplyWaitingForDevice {
            return "已记住单键映射开启状态；连接所选外接键盘后将自动应用。"
        }
        guard let device = selectedDevice, let identity = device.matchingIdentity else {
            return "请选择可识别的外接键盘。"
        }
        guard identity.isCompatibleGroup(in: devices) else {
            return "设备标识不唯一，不能启用映射。"
        }
        return "就绪：将向目标设备写入 \(enabledSingleKeyRuleCount) 条自定义单键映射（可在下方展开编辑）。"
    }

    var canApplyKeyboard: Bool {
        guard !mappingActive, !mappingBusy, !hasRecovery,
              case .valid = activeSingleKeyValidation,
              let device = selectedDevice,
              let identity = device.matchingIdentity else {
            return false
        }
        return identity.isCompatibleGroup(in: devices)
    }

    // MARK: - 生命周期与内存治理

    func setSettingsWindowOpen(_ open: Bool) {
        isSettingsWindowOpen = open
        if open {
            refreshAll()
            refreshAccessibilityPermission()
            refreshRunningApps()
            if let displayID = selectedDisplay?.id {
                loadColorProfilesIfNeeded(for: displayID)
            }
            sampleMemoryFootprint()
        } else {
            trimMemoryCachesIfIdle()
        }
    }

    func setMenuPopoverOpen(_ open: Bool) {
        isMenuPopoverOpen = open
        if open {
            refreshDisplays(probeDDC: true)
            refreshDevices()
            refreshAccessibilityPermission()
        } else {
            trimMemoryCachesIfIdle()
        }
    }

    func trimMemoryCaches() {
        colorProfilesByDisplay.removeAll(keepingCapacity: false)
        runningApps.removeAll(keepingCapacity: false)
        URLCache.shared.removeAllCachedResponses()
        displayManager?.releaseNonEssentialCaches()
        sampleMemoryFootprint()
    }

    private func trimMemoryCachesIfIdle() {
        guard !isSettingsWindowOpen, !isMenuPopoverOpen else { return }
        trimMemoryCaches()
    }

    func sampleMemoryFootprint() {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            memoryFootprintMB = Double(info.phys_footprint) / (1024.0 * 1024.0)
        }
    }

    func prepareForTermination() -> Bool {
        hiDPIConfirmationPanel.dismissWithoutAction()
        flushPendingSave()
        if hasRecovery {
            if isRecoveryDeviceOnline {
                do {
                    try transaction.restore()
                    mappingActive = false
                    appliedSingleKeyMappings = []
                    mappingMessage = nil
                    refreshRecoveryState()
                } catch {
                    mappingMessage = "退出前恢复键盘映射失败：\(error.localizedDescription)"
                    refreshRecoveryState()
                    return false
                }
            } else {
                // 设备已拔出离线时，macOS 已清空挥发性 HID 映射，直接清理日志而不阻断退出/热更新
                try? journal.remove()
                mappingActive = false
                appliedSingleKeyMappings = []
                refreshRecoveryState()
            }
        }
        mouseController.shutdown()
        shortcutController.shutdown()
        displayManager?.shutdownCleanup()
        return true
    }

    // MARK: - 刷新

    func refreshAll() {
        refreshDevices()
        refreshDisplays(probeDDC: true)
        updateLoginStatus()
    }

    func refreshDevices() {
        guard let deviceManager else { return }
        let current = deviceManager.devices()
        if current != devices {
            devices = current
        }
        if selectedDevice == nil {
            autoApplyBlockedDevice = nil
        }
        if mappingActive && selectedDevice == nil {
            mappingActive = false
            appliedSingleKeyMappings = []
            mappingMessage = configuration.singleKeyMappingEnabled
                ? "键盘已断开；重新连接后将自动恢复单键映射。"
                : "键盘已断开；恢复记录已保留，请重新连接后暂停映射。"
        }
        if configuration.singleKeyMappingEnabled && !mappingActive && selectedDevice != nil {
            reconcileRememberedSingleKeyMappingIfNeeded()
        }
        syncShortcutController()
    }

    func refreshDisplays(probeDDC: Bool = false) {
        guard let displayManager else { return }
        let collected = displayManager.collectDisplays(
            preferences: configuration.displayPreferences,
            probeDDC: probeDDC
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshDisplays(probeDDC: false)
            }
        }
        if collected != displays {
            displays = collected
        }
        if let selectedDisplayID, collected.contains(where: { $0.id == selectedDisplayID }) {
            return
        }
        selectedDisplayID = collected.first?.id
    }

    // MARK: - 键盘控制

    func selectDevice(_ device: KeyboardDevice) {
        if mappingActive || (hasRecovery && isRecoveryDeviceOnline) {
            mappingMessage = "请先恢复当前在线设备的映射。"
            return
        }
        if hasRecovery && !isRecoveryDeviceOnline {
            try? journal.remove()
            refreshRecoveryState()
        }
        configuration.selectedDevice = device.matchingIdentity
        autoApplyBlockedDevice = nil
        mappingMessage = nil
        saveConfiguration()
        syncShortcutController()
        if configuration.singleKeyMappingEnabled {
            reconcileRememberedSingleKeyMappingIfNeeded()
        }
    }

    func applyWindowsKeyboard() {
        applySingleKeyMappings()
    }

    func applySingleKeyMappings() {
        guard canApplyKeyboard,
              let identity = selectedDevice?.matchingIdentity,
              case .valid(let mappings) = activeSingleKeyValidation else { return }
        mappingBusy = true
        autoApplyBlockedDevice = nil
        mappingMessage = nil
        let tx = transaction
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<Void, Error> = Result {
                try tx.apply(device: identity, mappings: mappings)
            }
            await MainActor.run {
                guard let self else { return }
                self.mappingBusy = false
                switch result {
                case .success:
                    self.mappingActive = true
                    self.appliedSingleKeyMappings = mappings
                    self.configuration.singleKeyMappingEnabled = true
                    self.configuration.preferredMode = .windows
                    self.autoApplyBlockedDevice = nil
                    self.mappingMessage = nil
                    self.saveConfiguration()
                case .failure(let error):
                    self.mappingMessage = "无法启用映射：\(error.localizedDescription)"
                }
                self.refreshRecoveryState()
            }
        }
    }

    func reapplySingleKeyMappings() {
        guard mappingActive, !mappingBusy,
              let identity = selectedDevice?.matchingIdentity else { return }
        guard case .valid(let mappings) = activeSingleKeyValidation else {
            mappingMessage = activeSingleKeyValidation.errorMessage
            return
        }
        mappingBusy = true
        autoApplyBlockedDevice = nil
        mappingMessage = nil
        let tx = transaction
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try tx.restore()
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.mappingBusy = false
                    self.mappingMessage = "无法重新应用映射（恢复旧映射失败）：\(error.localizedDescription)"
                    self.refreshRecoveryState()
                }
                return
            }

            let applyResult: Result<Void, Error> = Result {
                try tx.apply(device: identity, mappings: mappings)
            }
            await MainActor.run {
                guard let self else { return }
                self.mappingBusy = false
                switch applyResult {
                case .success:
                    self.mappingActive = true
                    self.appliedSingleKeyMappings = mappings
                    self.configuration.singleKeyMappingEnabled = true
                    self.configuration.preferredMode = .windows
                    self.autoApplyBlockedDevice = nil
                    self.mappingMessage = nil
                    self.saveConfiguration()
                case .failure(let error):
                    self.mappingActive = false
                    self.appliedSingleKeyMappings = []
                    self.mappingMessage = "旧映射已恢复，但新映射写入失败：\(error.localizedDescription)"
                }
                self.refreshRecoveryState()
            }
        }
    }

    func restoreKeyboardMapping() {
        guard !mappingBusy else { return }
        mappingBusy = true
        autoApplyBlockedDevice = nil
        let tx = transaction
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<Void, Error> = Result {
                try tx.restore()
            }
            await MainActor.run {
                guard let self else { return }
                self.mappingBusy = false
                switch result {
                case .success:
                    self.mappingActive = false
                    self.appliedSingleKeyMappings = []
                    self.configuration.singleKeyMappingEnabled = false
                    self.configuration.preferredMode = .unchanged
                    self.autoApplyBlockedDevice = nil
                    self.mappingMessage = nil
                    self.saveConfiguration()
                case .failure(let error):
                    self.mappingMessage = "无法恢复映射：\(error.localizedDescription)"
                }
                self.refreshRecoveryState()
            }
        }
    }

    func disableRememberedSingleKeyMapping() {
        configuration.singleKeyMappingEnabled = false
        configuration.preferredMode = .unchanged
        autoApplyBlockedDevice = nil
        mappingMessage = nil
        if hasRecovery, !isRecoveryDeviceOnline {
            try? journal.remove()
            refreshRecoveryState()
        }
        saveConfiguration()
    }

    private func reconcileRememberedSingleKeyMappingIfNeeded() {
        guard configuration.singleKeyMappingEnabled,
              !mappingBusy,
              let identity = selectedDevice?.matchingIdentity,
              identity.isCompatibleGroup(in: devices),
              autoApplyBlockedDevice != identity,
              case .valid(let mappings) = activeSingleKeyValidation else {
            return
        }
        mappingBusy = true
        let tx = transaction
        Task.detached(priority: .utility) { [weak self] in
            let result: Result<MappingReconcileOutcome, Error> = Result {
                try tx.reconcile(device: identity, mappings: mappings)
            }
            await MainActor.run {
                guard let self else { return }
                self.mappingBusy = false
                switch result {
                case .success:
                    self.mappingActive = true
                    self.appliedSingleKeyMappings = mappings
                    self.autoApplyBlockedDevice = nil
                    self.mappingMessage = nil
                case .failure(let error):
                    self.autoApplyBlockedDevice = identity
                    self.mappingMessage = "自动应用单键映射失败：\(error.localizedDescription)"
                }
                self.refreshRecoveryState()
            }
        }
    }

    func discardOfflineRecovery() {
        guard hasRecovery, !isRecoveryDeviceOnline else { return }
        do {
            try journal.remove()
            mappingActive = false
            appliedSingleKeyMappings = []
            autoApplyBlockedDevice = nil
            mappingMessage = "已清除离线设备的历史恢复记录，现在可选择键盘并启用映射。"
        } catch {
            mappingMessage = "无法清除恢复记录：\(error.localizedDescription)"
        }
        refreshRecoveryState()
    }

    @discardableResult
    func addSingleKeyRule(sourceUsage: UInt64, destinationUsage: UInt64) -> String? {
        if sourceUsage == destinationUsage {
            return "来源按键与目标按键不能相同。"
        }
        if configuration.singleKeyMappings.contains(where: { $0.sourceUsage == sourceUsage }) {
            return "已存在来源同为「\(HIDKeyCatalog.label(for: sourceUsage))」的单键规则。"
        }
        configuration.singleKeyMappings.append(
            SingleKeyRule(sourceUsage: sourceUsage, destinationUsage: destinationUsage, enabled: true)
        )
        autoApplyBlockedDevice = nil
        mappingMessage = nil
        saveConfiguration()
        return nil
    }

    func toggleSingleKeyRule(id: UUID, enabled: Bool) {
        guard let idx = configuration.singleKeyMappings.firstIndex(where: { $0.id == id }) else { return }
        configuration.singleKeyMappings[idx].enabled = enabled
        autoApplyBlockedDevice = nil
        mappingMessage = nil
        saveConfiguration()
    }

    func removeSingleKeyRule(id: UUID) {
        configuration.singleKeyMappings.removeAll { $0.id == id }
        autoApplyBlockedDevice = nil
        mappingMessage = nil
        saveConfiguration()
    }

    func applySingleKeyPreset(_ preset: SingleKeyPreset) {
        if preset == .macLayout {
            resetSingleKeyRulesToMacDefault()
            return
        }
        let outcome = SingleKeyMappingEngine.mergePreset(preset.rules, into: configuration.singleKeyMappings)
        configuration.singleKeyMappings = outcome.merged
        autoApplyBlockedDevice = nil
        saveConfiguration()
        if outcome.addedCount > 0 {
            mappingMessage = "已添加 \(outcome.addedCount) 条单键预设\(outcome.skippedCount > 0 ? "（跳过 \(outcome.skippedCount) 条冲突项）" : "")。"
        } else {
            mappingMessage = "所选预设的来源按键已存在于单键规则列表中。"
        }
    }

    func resetSingleKeyRulesToMacDefault() {
        configuration.singleKeyMappings = SingleKeyRule.defaultMacLayout
        autoApplyBlockedDevice = nil
        mappingMessage = nil
        saveConfiguration()
    }

    // MARK: - 组合快捷键映射控制

    func updateShortcutMapping(_ update: (inout ShortcutMappingPreference) -> Void) {
        update(&configuration.shortcutMapping)
        saveConfiguration()
        let hasActiveRule = configuration.shortcutMapping.rules.contains {
            $0.enabled && $0.source.isValidSource && $0.destination.isValidDestination && $0.source != $0.destination
        }
        if configuration.shortcutMapping.enabled && hasActiveRule && !MouseScrollController.hasAccessibilityPermission() {
            _ = MouseScrollController.requestAccessibilityPermission()
        }
        refreshAccessibilityPermission()
    }

    @discardableResult
    func addShortcutRule(name: String, source: KeyCombo, destination: KeyCombo) -> String? {
        if let validationError = ShortcutMappingEngine.validateCandidate(
            source: source,
            destination: destination,
            existingRules: configuration.shortcutMapping.rules
        ) {
            return validationError
        }
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let ruleName = cleanedName.isEmpty ? "\(source.displayText) → \(destination.displayText)" : cleanedName
        let rule = ShortcutRule(name: ruleName, source: source, destination: destination, enabled: true)
        shortcutMessage = nil
        updateShortcutMapping { pref in
            pref.rules.append(rule)
        }
        return nil
    }

    @discardableResult
    func toggleShortcutRule(id: UUID, enabled: Bool) -> String? {
        guard let idx = configuration.shortcutMapping.rules.firstIndex(where: { $0.id == id }) else { return nil }
        let target = configuration.shortcutMapping.rules[idx]
        if enabled {
            if let conflict = configuration.shortcutMapping.rules.first(where: {
                $0.id != id && $0.enabled && $0.source == target.source
            }) {
                return "启用失败：与现有规则「\(conflict.name)」的来源按键冲突。"
            }
        }
        shortcutMessage = nil
        updateShortcutMapping { pref in
            guard let i = pref.rules.firstIndex(where: { $0.id == id }) else { return }
            pref.rules[i].enabled = enabled
        }
        return nil
    }

    func removeShortcutRule(id: UUID) {
        shortcutMessage = nil
        updateShortcutMapping { pref in
            pref.rules.removeAll { $0.id == id }
        }
    }

    func clearShortcutRules() {
        shortcutMessage = nil
        updateShortcutMapping { pref in
            pref.rules.removeAll()
        }
    }

    func importShortcutPresetPack(_ pack: ShortcutPresetPack) {
        let outcome = ShortcutMappingEngine.mergePresets(pack.rules, into: configuration.shortcutMapping.rules)
        updateShortcutMapping { pref in
            pref.rules = outcome.merged
        }
        if outcome.addedCount > 0 {
            shortcutMessage = "已导入「\(pack.shortTitle)」共 \(outcome.addedCount) 条规则\(outcome.skippedCount > 0 ? "（跳过 \(outcome.skippedCount) 条同源冲突）" : "")。"
        } else {
            shortcutMessage = "「\(pack.shortTitle)」中的规则均已存在，未重复导入。"
        }
    }

    func addShortcutExcludedApp(bundleID: String) {
        let cleaned = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        guard !configuration.shortcutMapping.excludedBundleIDs.contains(where: {
            $0.caseInsensitiveCompare(cleaned) == .orderedSame
        }) else {
            return
        }
        updateShortcutMapping { $0.excludedBundleIDs.append(cleaned) }
    }

    func removeShortcutExcludedApp(bundleID: String) {
        updateShortcutMapping { pref in
            pref.excludedBundleIDs.removeAll { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
        }
    }

    func addCommonTerminalExclusionsForShortcuts() {
        let terminals = ["com.apple.Terminal", "com.googlecode.iterm2"]
        updateShortcutMapping { pref in
            for bundleID in terminals where !pref.excludedBundleIDs.contains(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame }) {
                pref.excludedBundleIDs.append(bundleID)
            }
        }
    }

    func setShortcutRecordingSuspended(_ suspended: Bool) {
        shortcutController.setRecordingSuspended(suspended)
    }

    private func syncShortcutController() {
        let pref = configuration.shortcutMapping
        let online = isExternalKeyboardOnlineForShortcuts
        let shouldRun = ShortcutMappingEngine.shouldRunTap(preference: pref, isExternalKeyboardOnline: online)
        let active = shortcutController.apply(preference: pref, isExternalKeyboardOnline: online)
        shortcutMappingActive = shouldRun && active

        if pref.enabled && shortcutEnabledRuleCount == 0 {
            shortcutMessage = "尚未启用任何组合快捷键规则；当前零键盘监听。"
        } else if pref.enabled && pref.scope == .onlyWhenExternalKeyboardConnected && !online {
            shortcutMessage = "所选外接键盘当前未连接，组合键监听已自动休眠（0% 占用）。"
        } else if shouldRun && !accessibilityTrusted {
            shortcutMessage = "请在系统设置 → 隐私与安全性 → 辅助功能中允许 DeskBridge，以启用组合快捷键映射（所有匹配仅本地执行）。"
        } else if shouldRun && !active {
            shortcutMessage = "无法创建组合键事件拦截，请重新授权辅助功能权限。"
        } else if shortcutMappingActive {
            // 保留导入预设等短期提示语仅在非错误态自动展示
            if let existing = shortcutMessage, existing.hasPrefix("请在系统设置") || existing.hasPrefix("无法创建") || existing.hasPrefix("所选外接") || existing.hasPrefix("尚未启用") {
                shortcutMessage = nil
            }
        } else {
            if let existing = shortcutMessage, existing.hasPrefix("请在系统设置") || existing.hasPrefix("无法创建") || existing.hasPrefix("所选外接") || existing.hasPrefix("尚未启用") {
                shortcutMessage = nil
            }
        }
    }

    private func recoverOnStart() {
        guard hasRecovery else { return }
        let tx = transaction
        Task.detached(priority: .utility) { [weak self] in
            let result: Result<Void, Error> = Result {
                try tx.restore()
            }
            await MainActor.run {
                guard let self else { return }
                switch result {
                case .success:
                    self.mappingMessage = "已恢复上次运行前的键盘映射。"
                case .failure(let error):
                    self.mappingMessage = "有未恢复的映射：\(error.localizedDescription)"
                }
                self.refreshRecoveryState()
            }
        }
    }

    private func refreshRecoveryState() {
        let saved = try? journal.load()
        recoveryDevice = saved?.device
        hasRecovery = saved != nil
    }

    // MARK: - 鼠标滚轮控制

    func refreshAccessibilityPermission() {
        let trusted = MouseScrollController.hasAccessibilityPermission()
        if trusted != accessibilityTrusted {
            accessibilityTrusted = trusted
        }
        syncMouseController()
        syncShortcutController()
    }

    func requestAccessibilityPermission() {
        _ = MouseScrollController.requestAccessibilityPermission()
        refreshAccessibilityPermission()
    }

    func openAccessibilitySettings() {
        MouseScrollController.openAccessibilitySettings()
    }

    func refreshRunningApps() {
        runningApps = mouseController.runningRegularApps()
    }

    func updateMouseScroll(_ update: (inout MouseScrollPreference) -> Void) {
        update(&configuration.mouseScroll)
        saveConfiguration()
        if configuration.mouseScroll.enabled && !MouseScrollController.hasAccessibilityPermission() {
            _ = MouseScrollController.requestAccessibilityPermission()
        }
        refreshAccessibilityPermission()
    }

    func addExcludedApp(bundleID: String) {
        let cleaned = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        guard !configuration.mouseScroll.excludedBundleIDs.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) else {
            return
        }
        updateMouseScroll { $0.excludedBundleIDs.append(cleaned) }
    }

    func removeExcludedApp(bundleID: String) {
        updateMouseScroll { pref in
            pref.excludedBundleIDs.removeAll { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
        }
    }

    private func syncMouseController() {
        let active = mouseController.apply(preference: configuration.mouseScroll)
        mouseScrollActive = configuration.mouseScroll.enabled && active
        if configuration.mouseScroll.enabled && !accessibilityTrusted {
            mouseMessage = "请在系统设置 → 隐私与安全性 → 辅助功能中允许 DeskBridge，以接管外接鼠标滚轮（鼠标引擎仅监听滚轮事件）。"
        } else if configuration.mouseScroll.enabled && !active {
            mouseMessage = "无法创建滚轮事件拦截，请重新授权辅助功能权限。"
        } else {
            mouseMessage = nil
        }
    }

    // MARK: - 显示器控制

    func selectDisplay(_ id: CGDirectDisplayID) {
        selectedDisplayID = id
        if isSettingsWindowOpen {
            loadColorProfilesIfNeeded(for: id)
        }
    }

    /// 拖动滑块期间实时预览亮度，不触发 `@Observable` 状态重建与磁盘写盘
    func previewBrightness(_ value: Double, for display: DisplayInfo) {
        guard let displayManager else { return }
        let currentPref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        _ = displayManager.setBrightness(value, for: display, preference: currentPref, commit: false)
    }

    func setBrightness(_ value: Double, for display: DisplayInfo) {
        guard let displayManager else { return }
        let currentPref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        let updatedPref = displayManager.setBrightness(value, for: display, preference: currentPref, commit: true)
        if let idx = displays.firstIndex(where: { $0.id == display.id }),
           abs(displays[idx].brightness - value) > 0.0005 {
            displays[idx].brightness = value
        }
        if updatedPref != currentPref {
            configuration.displayPreferences[display.storageKey] = updatedPref
            scheduleSaveConfiguration()
        }
    }

    func setCombinedBrightnessEnabled(_ enabled: Bool, for display: DisplayInfo) {
        guard let displayManager else { return }
        let currentPref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        let updatedPref = displayManager.setCombinedBrightnessEnabled(enabled, for: display, preference: currentPref)
        configuration.displayPreferences[display.storageKey] = updatedPref
        saveConfiguration()
        refreshDisplays(probeDDC: false)
    }

    /// 拖动滑块期间实时预览 DDC 硬件对比度，不触发主视图高频重建
    func previewDDCContrast(_ value: Double, for display: DisplayInfo) {
        displayManager?.setDDCContrast(value, for: display.id, commit: false)
    }

    func setDDCContrast(_ value: Double, for display: DisplayInfo) {
        displayManager?.setDDCContrast(value, for: display.id, commit: true)
        if let idx = displays.firstIndex(where: { $0.id == display.id }),
           abs(displays[idx].ddcContrast - value) > 0.0005 {
            displays[idx].ddcContrast = value
        }
    }

    func setRefreshRate(_ rate: Double, for display: DisplayInfo) {
        guard !isApplyingDisplayAction else { return }
        isApplyingDisplayAction = true
        defer { isApplyingDisplayAction = false }

        displayMessage = nil
        guard let displayManager else { return }
        if !displayManager.setRefreshRate(rate, for: display) {
            displayMessage = "切换刷新率未成功，显示器可能不支持该组合。"
        }
        refreshDisplays(probeDDC: false)
    }

    /// 保持用户原有分辨率不变（如 1080p / 2K / 3K），原地开启系统原生 2× HiDPI，并在切换成功后弹出 15 秒确认浮窗
    func enableInPlaceNativeHiDPI(for display: DisplayInfo) async {
        guard !isApplyingDisplayAction, let displayManager else { return }
        isApplyingDisplayAction = true
        displayMessage = nil
        defer { isApplyingDisplayAction = false }

        do {
            let outcome = try await displayManager.enableInPlaceNativeHiDPI(for: display)
            if outcome.requiresUserConfirmation || (outcome.appliedDescriptor?.isNativeHiDPI ?? false) {
                var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
                pref.hiDPIEnabled = true
                pref.preferredHiDPIWidth = outcome.appliedDescriptor?.logicalWidth ?? display.inPlaceTargetWidth
                pref.preferredHiDPIHeight = outcome.appliedDescriptor?.logicalHeight ?? display.inPlaceTargetHeight
                configuration.displayPreferences[display.storageKey] = pref
                saveConfiguration()
            }
            refreshDisplays(probeDDC: false)
            displayMessage = outcome.message
            presentHiDPIConfirmationIfNeeded(outcome: outcome, storageKey: display.storageKey, displayManager: displayManager)
        } catch {
            displayMessage = error.localizedDescription
        }
    }

    func softReconnectAndActivateHiDPI(for display: DisplayInfo) async {
        guard !isApplyingDisplayAction, let displayManager else { return }
        isApplyingDisplayAction = true
        displayMessage = nil
        defer { isApplyingDisplayAction = false }

        do {
            let outcome = try await displayManager.softReconnectAndActivateInPlaceHiDPI(for: display)
            if outcome.requiresUserConfirmation || (outcome.appliedDescriptor?.isNativeHiDPI ?? false) {
                var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
                pref.hiDPIEnabled = true
                pref.preferredHiDPIWidth = outcome.appliedDescriptor?.logicalWidth ?? display.inPlaceTargetWidth
                pref.preferredHiDPIHeight = outcome.appliedDescriptor?.logicalHeight ?? display.inPlaceTargetHeight
                configuration.displayPreferences[display.storageKey] = pref
                saveConfiguration()
            }
            refreshDisplays(probeDDC: false)
            displayMessage = outcome.message
            presentHiDPIConfirmationIfNeeded(outcome: outcome, storageKey: display.storageKey, displayManager: displayManager)
        } catch {
            displayMessage = error.localizedDescription
        }
    }

    func applyHiDPIPreset(_ preset: HiDPIPreset, for display: DisplayInfo) async {
        guard !isApplyingDisplayAction, let displayManager else { return }
        isApplyingDisplayAction = true
        displayMessage = nil
        defer { isApplyingDisplayAction = false }

        let outcome = await displayManager.applyHiDPIPreset(preset, for: display)
        if outcome.requiresUserConfirmation {
            var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
            pref.hiDPIEnabled = true
            pref.preferredHiDPIWidth = preset.logicalWidth
            pref.preferredHiDPIHeight = preset.logicalHeight
            configuration.displayPreferences[display.storageKey] = pref
            saveConfiguration()
        }
        refreshDisplays(probeDDC: false)
        displayMessage = outcome.message
        presentHiDPIConfirmationIfNeeded(outcome: outcome, storageKey: display.storageKey, displayManager: displayManager)
    }

    func recoverFromOversizedLoDPI(for display: DisplayInfo) async {
        guard !isApplyingDisplayAction, let displayManager else { return }
        isApplyingDisplayAction = true
        displayMessage = nil
        defer { isApplyingDisplayAction = false }

        hiDPIConfirmationPanel.dismissWithoutAction()
        let outcome = await displayManager.recoverFromOversizedLoDPI(for: display)
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        pref.hiDPIEnabled = false
        configuration.displayPreferences[display.storageKey] = pref
        saveConfiguration()
        refreshDisplays(probeDDC: false)
        displayMessage = outcome.message
    }

    private func presentHiDPIConfirmationIfNeeded(
        outcome: HiDPIActivationOutcome,
        storageKey: String,
        displayManager: DisplayManager
    ) {
        guard outcome.requiresUserConfirmation else { return }
        hiDPIConfirmationPanel.present(
            displayID: outcome.displayID,
            displayName: outcome.displayName,
            appliedDescriptor: outcome.appliedDescriptor
        ) { [weak self] in
            guard let self else { return }
            if let snapshot = outcome.previousSnapshot {
                let reverted = await displayManager.restoreSnapshot(snapshot, for: outcome.displayID)
                var pref = self.configuration.displayPreferences[storageKey] ?? DisplayPreference()
                pref.hiDPIEnabled = snapshot.isHiDPI
                if snapshot.isHiDPI {
                    pref.preferredHiDPIWidth = snapshot.logicalWidth
                    pref.preferredHiDPIHeight = snapshot.logicalHeight
                }
                self.configuration.displayPreferences[storageKey] = pref
                self.saveConfiguration()
                self.refreshDisplays(probeDDC: false)
                self.displayMessage = reverted
                    ? "已自动还原切换前的显示模式：\(snapshot.summary)。"
                    : "自动还原已尝试执行，请确认当前显示模式是否已恢复。"
            }
        }
    }

    func restoreNativeLoDPI(for display: DisplayInfo) {
        guard !isApplyingDisplayAction else { return }
        isApplyingDisplayAction = true
        defer { isApplyingDisplayAction = false }

        displayMessage = nil
        guard let displayManager else { return }
        if displayManager.restoreNativeLoDPI(for: display) {
            var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
            pref.hiDPIEnabled = false
            configuration.displayPreferences[display.storageKey] = pref
            saveConfiguration()
            refreshDisplays(probeDDC: false)
        } else {
            displayMessage = "未能找到对应的原始 1× LoDPI 显示模式。"
        }
    }

    func addCustomHiDPIResolution(width: Int, height: Int, for display: DisplayInfo) {
        guard width >= 1280, height >= 720, width <= display.nativePixelWidth, height <= display.nativePixelHeight, width * 2 <= 7680, height * 2 <= 4320 else {
            displayMessage = "自定义逻辑分辨率需在 1280×720 到面板物理分辨率（\(display.nativeSummary)）之间。"
            return
        }
        let evenRes = CustomLogicalResolution(width: (width / 2) * 2, height: (height / 2) * 2)
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        if !pref.customHiDPIResolutions.contains(evenRes) {
            pref.customHiDPIResolutions.append(evenRes)
            configuration.displayPreferences[display.storageKey] = pref
            saveConfiguration()
            refreshDisplays(probeDDC: false)
        }
        displayMessage = nil
    }

    func removeCustomHiDPIResolution(_ resolution: CustomLogicalResolution, for display: DisplayInfo) {
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        pref.customHiDPIResolutions.removeAll { $0 == resolution }
        configuration.displayPreferences[display.storageKey] = pref
        saveConfiguration()
        refreshDisplays(probeDDC: false)
    }

    func installNativeHiDPI(for display: DisplayInfo) async {
        guard !isApplyingDisplayAction, let displayManager else { return }
        isApplyingDisplayAction = true
        displayMessage = nil
        defer { isApplyingDisplayAction = false }

        let resolutions = display.hiDPIEvaluation.recommendedOverrideResolutions
        do {
            try await displayManager.installNativeHiDPI(for: display, resolutions: resolutions)
            if display.canSoftReconnect {
                let outcome = try await displayManager.softReconnectAndActivateInPlaceHiDPI(for: display)
                refreshDisplays(probeDDC: false)
                displayMessage = outcome.message
                presentHiDPIConfirmationIfNeeded(outcome: outcome, storageKey: display.storageKey, displayManager: displayManager)
            } else {
                refreshDisplays(probeDDC: false)
                displayMessage = "成对系统原生 HiDPI 配置已写入，请重新插拔一次显示器视频线（或注销重登）生效。"
            }
        } catch {
            displayMessage = error.localizedDescription
        }
    }

    func uninstallNativeHiDPI(for display: DisplayInfo) async {
        guard !isApplyingDisplayAction, let displayManager else { return }
        isApplyingDisplayAction = true
        displayMessage = nil
        defer { isApplyingDisplayAction = false }

        do {
            try await displayManager.uninstallNativeHiDPI(for: display)
            var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
            pref.hiDPIEnabled = false
            configuration.displayPreferences[display.storageKey] = pref
            saveConfiguration()
            refreshDisplays(probeDDC: false)
            displayMessage = "已移除系统 Override 配置文件并恢复 1× LoDPI。"
        } catch {
            displayMessage = error.localizedDescription
        }
    }

    func loadColorProfilesIfNeeded(for displayID: CGDirectDisplayID, force: Bool = false) {
        if !force, colorProfilesByDisplay[displayID] != nil { return }
        guard !loadingColorProfileDisplayIDs.contains(displayID) else { return }
        loadingColorProfileDisplayIDs.insert(displayID)

        Task.detached(priority: .utility) { [weak self] in
            let profiles = DisplayColorService.enumerateAvailableProfiles(for: displayID)
            await MainActor.run {
                guard let self else { return }
                self.loadingColorProfileDisplayIDs.remove(displayID)
                if self.isSettingsWindowOpen {
                    self.colorProfilesByDisplay[displayID] = profiles
                }
            }
        }
    }

    func selectColorProfile(_ profile: ColorProfileOption, for display: DisplayInfo) {
        displayMessage = nil
        guard let displayManager else { return }
        if !displayManager.selectColorProfile(profile, for: display.id) {
            displayMessage = "应用色彩描述文件失败。"
        }
        loadColorProfilesIfNeeded(for: display.id, force: true)
    }

    /// 拖动色温/Gamma 滑块期间仅写入色彩查找表，不刷新观察状态也不写入磁盘
    func previewColorAdjustment(
        for display: DisplayInfo,
        kelvin: Double? = nil,
        gamma: Double? = nil
    ) {
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        if let kelvin { pref.colorTemperatureKelvin = kelvin }
        if let gamma { pref.gammaAdjust = gamma }
        displayManager?.applyColorAdjustment(for: display, preference: pref)
    }

    func updateColorAdjustment(
        for display: DisplayInfo,
        enabled: Bool? = nil,
        kelvin: Double? = nil,
        gamma: Double? = nil
    ) {
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        if let enabled { pref.colorAdjustEnabled = enabled }
        if let kelvin { pref.colorTemperatureKelvin = kelvin }
        if let gamma { pref.gammaAdjust = gamma }
        configuration.displayPreferences[display.storageKey] = pref
        scheduleSaveConfiguration()

        if let idx = displays.firstIndex(where: { $0.id == display.id }) {
            displays[idx].colorAdjustEnabled = pref.colorAdjustEnabled
            displays[idx].colorTemperatureKelvin = pref.colorTemperatureKelvin
            displays[idx].gammaAdjust = pref.gammaAdjust
            displayManager?.applyColorAdjustment(for: displays[idx], preference: pref)
        }
    }

    func resetColor(for display: DisplayInfo) {
        displayMessage = nil
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        pref.colorAdjustEnabled = false
        pref.colorTemperatureKelvin = ColorTemperatureMath.neutralKelvin
        pref.gammaAdjust = 1.0
        configuration.displayPreferences[display.storageKey] = pref
        saveConfiguration()

        if let idx = displays.firstIndex(where: { $0.id == display.id }) {
            displays[idx].colorAdjustEnabled = false
            displays[idx].colorTemperatureKelvin = ColorTemperatureMath.neutralKelvin
            displays[idx].gammaAdjust = 1.0
            displayManager?.resetColor(for: displays[idx])
        }
        loadColorProfilesIfNeeded(for: display.id, force: true)
    }

    // MARK: - 软件热更新（GitHub Releases）

    func setAutoCheckUpdate(_ enabled: Bool) {
        configuration.update.autoCheckOnLaunch = enabled
        saveConfiguration()
    }

    func checkForUpdates(silentIfUpToDate: Bool = false) async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        if !silentIfUpToDate {
            updateStatusMessage = "正在检查 GitHub Releases..."
        }
        defer { isCheckingUpdate = false }

        do {
            let result = try await updater.checkForUpdates(
                repository: UpdatePreference.defaultRepository,
                currentVersion: currentAppVersion
            )
            switch result {
            case .upToDate(_, let latest):
                availableRelease = nil
                stagedUpdateAppURL = nil
                if !silentIfUpToDate {
                    updateStatusMessage = "已是最新版本（v\(latest.displayString)）"
                }
            case .updateAvailable(let release):
                if silentIfUpToDate, configuration.update.skippedVersion == release.tagName {
                    return
                }
                availableRelease = release
                stagedUpdateAppURL = nil
                updateStatusMessage = "发现新版本：\(release.tagName)"
            case .noSuitableAsset(let version):
                availableRelease = nil
                if !silentIfUpToDate {
                    updateStatusMessage = "发现新版本 v\(version.displayString)，但未找到 .zip 安装包"
                }
            case .invalidVersion:
                if !silentIfUpToDate {
                    updateStatusMessage = "版本号格式无法识别"
                }
            }
        } catch {
            if !silentIfUpToDate {
                updateStatusMessage = error.localizedDescription
            }
        }
    }

    func downloadAndInstallUpdate() async {
        guard let release = availableRelease, !isDownloadingUpdate else { return }
        isDownloadingUpdate = true
        downloadProgress = 0
        updateStatusMessage = "正在下载 \(release.zipAsset.name)..."

        do {
            let stagedURL = try await updater.downloadAndStage(release: release) { [weak self] progress in
                Task { @MainActor in
                    self?.downloadProgress = progress
                }
            }
            stagedUpdateAppURL = stagedURL
            downloadProgress = 1.0
            updateStatusMessage = "校验通过，正在安装并重启..."

            try updater.installStagedUpdateAndRelaunch(stagedAppURL: stagedURL) {
                prepareForTermination()
            }
        } catch {
            updateStatusMessage = error.localizedDescription
        }
        isDownloadingUpdate = false
    }

    func skipAvailableRelease() {
        guard let release = availableRelease else { return }
        configuration.update.skippedVersion = release.tagName
        saveConfiguration()
        availableRelease = nil
        updateStatusMessage = "已跳过 \(release.tagName)"
    }

    // MARK: - 主题、引导与登录项

    func setThemePreference(_ preference: ThemePreference) {
        configuration.themePreference = preference
        saveConfiguration()
    }

    func setMenuBarIconVisible(_ visible: Bool) {
        guard visible != configuration.showMenuBarIcon else { return }
        configuration.showMenuBarIcon = visible
        saveConfiguration()
        onIconVisibilityChanged?(configuration.showMenuBarIcon, configuration.showDockIcon)
    }

    func setDockIconVisible(_ visible: Bool) {
        guard visible != configuration.showDockIcon else { return }
        configuration.showDockIcon = visible
        saveConfiguration()
        onIconVisibilityChanged?(configuration.showMenuBarIcon, configuration.showDockIcon)
    }

    func completeOnboarding() {
        configuration.onboardingComplete = true
        saveConfiguration()
        showingOnboarding = false
    }

    func updateLoginStatus() {
        switch SMAppService.mainApp.status {
        case .enabled: loginStatus = "已开启"
        case .notRegistered: loginStatus = "未开启"
        case .requiresApproval: loginStatus = "需要在系统设置中批准"
        case .notFound: loginStatus = "不可用"
        @unknown default: loginStatus = "未知"
        }
    }

    func setLogin(enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            errorMessage = "登录项设置失败：\(error.localizedDescription)"
        }
        updateLoginStatus()
    }

    private func scheduleSaveConfiguration(delay: TimeInterval = 0.4) {
        guard configurationWritable else { return }
        pendingSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingSaveWorkItem = nil
            self?.saveConfiguration()
        }
        pendingSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func flushPendingSave() {
        guard let pendingSaveWorkItem else { return }
        pendingSaveWorkItem.cancel()
        self.pendingSaveWorkItem = nil
        saveConfiguration()
    }

    private func saveConfiguration() {
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil
        guard configurationWritable else { return }
        do {
            try store.save(configuration)
        } catch {
            errorMessage = "配置保存失败：\(error.localizedDescription)"
        }
    }
}
