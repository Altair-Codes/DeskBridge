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
    case fans = "温控风扇"
    case settings = "设置"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .displays: return "display"
        case .keyboard: return "keyboard"
        case .mouse: return "computermouse"
        case .fans: return "fanblades"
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
    var accessibilityTrusted = false
    @ObservationIgnored private(set) lazy var signingStatus = CodeSigningDiagnostics.inspectCurrentProcess()
    var conflictingScrollApps: [String] = []
    var mouseScrollActive = false
    var mouseMessage: String?
    var runningApps: [(name: String, bundleID: String)] = []

    // 温控风扇状态
    var fanSnapshot: FanThermalSnapshot = .empty
    var fanBusy = false
    var fanMessage: String?

    // 热更新状态
    var isCheckingUpdate = false
    var isDownloadingUpdate = false
    var downloadProgress: Double = 0
    var updateStatusMessage = "尚未检查更新"
    var availableRelease: ReleaseInfo?
    var stagedUpdateAppURL: URL?

    // 护眼 / 日照定位 / 摄像头原彩 / 按 App 调色 / 专业 DDC / MiniMax 状态
    var solarSchedule: SolarDaySchedule = SolarLightingEngine.schedule(location: SolarLocationPreference())
    var isDetectingLocation = false
    var locationStatusMessage: String?
    var isCalibratingCamera = false
    var latestAmbientReading: AmbientLightReading?
    var availableCameras: [CameraDeviceInfo] = []
    var ambientCameraMessage: String?
    var activeFrontmostBundleID: String?
    var activeFrontmostAppName: String?
    var activeColorSourceByDisplay: [CGDirectDisplayID: EffectiveColorSource] = [:]
    var ddcAdvancedByDisplay: [CGDirectDisplayID: DDCAdvancedState] = [:]
    var miniMaxAPIKeyConfigured = false
    var isAnalyzingMiniMax = false
    var miniMaxRecommendation: AIColorRecommendation?
    var miniMaxMessage: String?

    private var isSettingsWindowOpen = false
    private var isMenuPopoverOpen = false
    private var needsDisplayModeOptions: Bool {
        isSettingsWindowOpen || isMenuPopoverOpen || isApplyingDisplayAction
    }

    private let journal: FileMappingJournalStore
    private let transaction: MappingTransaction
    private let store: ConfigurationStore
    private var configurationWritable = true
    private var wakeObserver: NSObjectProtocol?
    private var becomeActiveObserver: NSObjectProtocol?
    private var accessibilityChangeObserver: NSObjectProtocol?

    @ObservationIgnored private var deviceManager: KeyboardDeviceManager?
    @ObservationIgnored private var displayManager: DisplayManager?
    @ObservationIgnored private let mouseController = MouseScrollController()
    @ObservationIgnored private let shortcutController = KeyboardShortcutController()
    @ObservationIgnored private var fanService: FanControlService?
    @ObservationIgnored private let updater = AppUpdater()
    @ObservationIgnored private let hiDPIConfirmationPanel = HiDPIConfirmationPanelController()
    @ObservationIgnored private let ambientCameraService = AmbientLightCameraService()
    @ObservationIgnored private let locationGeoService = LocationGeoService()
    @ObservationIgnored private var ambientHysteresis = AmbientHysteresisState()
    @ObservationIgnored private var appColorController: AppColorProfileController?
    @ObservationIgnored private var eyeCareTimer: Timer?
    @ObservationIgnored private var keyboardAutoApplyTask: Task<Void, Never>?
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
        solarSchedule = SolarLightingEngine.schedule(location: configuration.solarLocation)

        deviceManager = KeyboardDeviceManager { [weak self] in
            Task { @MainActor in
                self?.refreshDevices()
            }
        }

        displayManager = DisplayManager { [weak self] topologyChanged in
            Task { @MainActor in
                guard let self else { return }
                self.refreshDisplays(probeDDC: topologyChanged, includeModeOptions: self.needsDisplayModeOptions)
            }
        }

        appColorController = AppColorProfileController { [weak self] bundleID, appName in
            guard let self else { return }
            self.activeFrontmostBundleID = bundleID
            self.activeFrontmostAppName = appName
            self.recomputeAllDisplayColors()
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.autoApplyBlockedDevice = nil
                self.refreshSolarSchedule()
                self.refreshAll()
                self.fanService?.handleSystemWake()
                if self.configuration.singleKeyMappingEnabled {
                    self.scheduleRememberedKeyboardAutoApply()
                }
            }
        }

        fanService = FanControlService { [weak self] snapshot in
            Task { @MainActor in
                self?.fanSnapshot = snapshot
            }
        }
        syncFanService(forceEvaluate: true)

        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAccessibilityPermission()
                self?.refreshSolarSchedule()
            }
        }

        accessibilityChangeObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                self?.refreshAccessibilityPermission()
            }
        }

        refreshAll()
        if configuration.singleKeyMappingEnabled {
            scheduleRememberedKeyboardAutoApply()
        } else {
            recoverOnStart()
        }
        if configuration.mouseScroll.enabled || configuration.shortcutMapping.enabled {
            refreshAccessibilityPermission()
        }
        syncEyeCareTimer()
        syncAppColorController()
        syncAmbientCameraService()
        recomputeAllDisplayColors()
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
        guard isSettingsWindowOpen != open else { return }
        isSettingsWindowOpen = open
        syncFanService(forceEvaluate: open)
        if open {
            refreshAll()
            refreshAccessibilityPermission()
            sampleMemoryFootprint()
        } else {
            trimMemoryCachesIfIdle()
        }
    }

    func setMenuPopoverOpen(_ open: Bool) {
        guard isMenuPopoverOpen != open else { return }
        isMenuPopoverOpen = open
        syncFanService(forceEvaluate: open)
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
        if !isApplyingDisplayAction {
            refreshDisplays(includeModeOptions: false)
        }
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
        keyboardAutoApplyTask?.cancel()
        keyboardAutoApplyTask = nil
        eyeCareTimer?.invalidate()
        eyeCareTimer = nil
        ambientCameraService.stop()
        appColorController?.shutdown()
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
        fanService?.shutdown(restoreAuto: configuration.fanControl.restoreAutoOnQuit)
        displayManager?.shutdownCleanup()
        return true
    }

    // MARK: - 刷新

    func refreshAll() {
        refreshDevices()
        refreshDisplays(probeDDC: true, includeModeOptions: needsDisplayModeOptions)
        if isSettingsWindowOpen { updateLoginStatus() }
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
        if configuration.singleKeyMappingEnabled && !mappingActive {
            healSelectedDeviceLocationIfNeeded()
            if selectedDevice != nil {
                reconcileRememberedSingleKeyMappingIfNeeded()
            }
        }
        syncShortcutController()
    }

    func refreshDisplays(probeDDC: Bool = false, includeModeOptions: Bool = true) {
        guard let displayManager else { return }
        let collected = displayManager.collectDisplays(
            preferences: configuration.displayPreferences,
            probeDDC: probeDDC,
            includeModeOptions: includeModeOptions
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshDisplays(includeModeOptions: self.needsDisplayModeOptions)
            }
        }
        if collected != displays {
            displays = collected
        }
        if let selectedDisplayID, collected.contains(where: { $0.id == selectedDisplayID }) {
            recomputeAllDisplayColors()
            return
        }
        selectedDisplayID = collected.first?.id
        recomputeAllDisplayColors()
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
        keyboardAutoApplyTask?.cancel()
        keyboardAutoApplyTask = nil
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

    /// 显式切换「启动 / 开机时自动启用单键映射」，供键盘设置页开关绑定。
    func setRememberedSingleKeyAutoStart(_ enabled: Bool) {
        if enabled {
            configuration.singleKeyMappingEnabled = true
            autoApplyBlockedDevice = nil
            saveConfiguration()
            scheduleRememberedKeyboardAutoApply()
        } else if mappingActive {
            restoreKeyboardMapping()
        } else {
            disableRememberedSingleKeyMapping()
        }
    }

    private func healSelectedDeviceLocationIfNeeded() {
        guard let target = configuration.selectedDevice else { return }
        if devices.contains(where: { $0.matchingIdentity == target }) {
            return
        }
        let matchingExternal = devices.filter {
            $0.matchingIdentity?.matchesVendorProduct(target) == true
        }
        let uniqueIdentities = Set(matchingExternal.compactMap(\.matchingIdentity))
        if uniqueIdentities.count == 1, let healed = uniqueIdentities.first {
            configuration.selectedDevice = healed
            saveConfiguration()
        }
    }

    private func scheduleRememberedKeyboardAutoApply() {
        keyboardAutoApplyTask?.cancel()
        guard configuration.singleKeyMappingEnabled else { return }

        healSelectedDeviceLocationIfNeeded()
        reconcileRememberedSingleKeyMappingIfNeeded()

        keyboardAutoApplyTask = Task { @MainActor [weak self] in
            for delayMs in [350, 1200, 2800] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, let self else { return }
                if self.mappingActive || !self.configuration.singleKeyMappingEnabled {
                    return
                }
                self.refreshDevices()
                self.healSelectedDeviceLocationIfNeeded()
                if self.selectedDevice != nil {
                    self.reconcileRememberedSingleKeyMappingIfNeeded()
                }
            }
        }
    }

    private func reconcileRememberedSingleKeyMappingIfNeeded() {
        healSelectedDeviceLocationIfNeeded()
        guard configuration.singleKeyMappingEnabled,
              !mappingBusy,
              let identity = selectedDevice?.matchingIdentity,
              identity.isCompatibleGroup(in: devices),
              autoApplyBlockedDevice != identity,
              case .valid(let mappings) = activeSingleKeyValidation else {
            return
        }
        let onlineIdentities = Set(devices.compactMap(\.matchingIdentity))
        mappingBusy = true
        let tx = transaction
        Task.detached(priority: .utility) { [weak self] in
            let result: Result<MappingReconcileOutcome, Error> = Result {
                try tx.reconcile(device: identity, mappings: mappings, onlineIdentities: onlineIdentities)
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
                    if let txError = error as? MappingTransactionError,
                       txError == .changedExternally || txError == .duplicateSource || txError == .conflictingSource {
                        self.autoApplyBlockedDevice = identity
                    }
                    self.mappingMessage = "自动应用单键映射暂未完成：\(error.localizedDescription)"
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
        if isSettingsWindowOpen {
            conflictingScrollApps = CodeSigningDiagnostics.detectConflictingScrollApps()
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

    /// 使用 macOS 官方 `tccutil reset` 清除可能因签名变更失效的本应用辅助功能记录，并打开系统设置重新勾选。
    func resetAccessibilityPermissionRecord() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.songh.deskbridge"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", bundleID]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        var resetSucceeded = false
        do {
            try process.run()
            process.waitUntilExit()
            resetSucceeded = (process.terminationStatus == 0)
        } catch {
            resetSucceeded = false
        }
        openAccessibilitySettings()
        refreshAccessibilityPermission()
        if !accessibilityTrusted {
            if resetSucceeded {
                mouseMessage = "已清除旧辅助功能记录。请在打开的系统设置「辅助功能」中点击「+」添加 DeskBridge 并开启开关，然后点击「重启 DeskBridge」。"
            } else {
                mouseMessage = "系统级授权记录需在打开的「辅助功能」列表中先选中 DeskBridge 点击左下角「−」彻底删除，再点「+」重新添加并开启开关，最后「重启 DeskBridge」。"
            }
        }
    }

    func relaunchApplication() {
        guard prepareForTermination() else { return }
        let appURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, _ in
            Task { @MainActor in
                NSApp.terminate(nil)
            }
        }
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
        if display.brightnessMode == .combined || display.brightnessMode == .software {
            let output = resolveColorOutput(for: display, brightnessOverride: value)
            displayManager.applyResolvedColorOutput(output, for: display)
        }
    }

    func setBrightness(_ value: Double, for display: DisplayInfo, isAutomatic: Bool = false) {
        guard let displayManager else { return }
        let currentPref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        let updatedPref = displayManager.setBrightness(value, for: display, preference: currentPref, commit: true)
        if let idx = displays.firstIndex(where: { $0.id == display.id }),
           abs(displays[idx].brightness - value) > 0.0005 {
            displays[idx].brightness = value
        }
        if !isAutomatic,
           configuration.ambientCamera.enabled,
           configuration.ambientCamera.autoBrightnessEnabled,
           let reading = ambientHysteresis.committedReading ?? latestAmbientReading {
            let anchor = configuration.ambientCamera.aiAnchorByDisplay[display.storageKey]
            let baselineTarget = AmbientAdaptationMath.recommendedBrightness(
                luma: reading.luma,
                currentBrightness: value,
                sensitivity: configuration.ambientCamera.brightnessSensitivity,
                deadband: 0.0,
                manualBias: 0.0,
                aiAnchor: anchor
            )
            let bias = min(max(value - baselineTarget, -0.30), 0.30)
            configuration.ambientCamera.manualBrightnessBiasByDisplay[display.storageKey] = bias
            scheduleSaveConfiguration()
        }
        if updatedPref != currentPref {
            configuration.displayPreferences[display.storageKey] = updatedPref
            scheduleSaveConfiguration()
        }
        recomputeAllDisplayColors()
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

    func setRefreshOption(_ option: DisplayRefreshOption, for display: DisplayInfo) {
        guard !isApplyingDisplayAction else { return }
        isApplyingDisplayAction = true
        defer { isApplyingDisplayAction = false }

        displayMessage = nil
        guard let displayManager else { return }
        if !displayManager.setRefreshOption(option, for: display) {
            displayMessage = "切换刷新率未成功，显示器可能不支持该组合。"
        }
        refreshDisplays(probeDDC: false)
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

    func applyDisplayModeItem(_ item: DisplayModeItem, for display: DisplayInfo) async {
        guard !isApplyingDisplayAction, let displayManager else { return }
        isApplyingDisplayAction = true
        displayMessage = nil
        defer { isApplyingDisplayAction = false }

        let outcome = await displayManager.applyDisplayModeItem(item, for: display)
        refreshDisplays(probeDDC: false)
        displayMessage = outcome.message
        presentHiDPIConfirmationIfNeeded(outcome: outcome, storageKey: display.storageKey, displayManager: displayManager)
    }

    func toggleFavoriteMode(_ item: DisplayModeItem, for display: DisplayInfo) {
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        let key = item.favoriteKey
        if pref.favoriteModeKeys.contains(key) {
            pref.favoriteModeKeys.removeAll { $0 == key }
        } else {
            pref.favoriteModeKeys.append(key)
        }
        configuration.displayPreferences[display.storageKey] = pref
        saveConfiguration()
    }

    func setColorDepth(bitsPerSample: Int, for display: DisplayInfo) {
        guard !isApplyingDisplayAction, let displayManager else { return }
        isApplyingDisplayAction = true
        displayMessage = nil
        defer { isApplyingDisplayAction = false }

        if !displayManager.setColorDepth(bitsPerSample: bitsPerSample, for: display.id) {
            displayMessage = "切换 \(bitsPerSample)-bit 色深未成功，当前分辨率或接口带宽可能不支持。"
        }
        refreshDisplays(probeDDC: false)
    }

    func setRotation(degrees: Int, for display: DisplayInfo) {
        guard !isApplyingDisplayAction, let displayManager else { return }
        let previousDegrees = display.rotationDegrees
        guard previousDegrees != degrees else { return }

        isApplyingDisplayAction = true
        displayMessage = nil
        defer { isApplyingDisplayAction = false }

        guard displayManager.setRotation(degrees: degrees, for: display.id) else {
            displayMessage = "旋转屏幕至 \(degrees)° 失败，系统驱动未开放该角度。"
            return
        }
        refreshDisplays(probeDDC: false)
        if degrees != 0 {
            hiDPIConfirmationPanel.present(
                displayID: display.id,
                displayName: display.name,
                appliedDescriptor: nil,
                customTitle: "确认 \(display.name) 屏幕方向（\(degrees)°）",
                customSummary: "当前方向已切换为 \(degrees)°",
                customDetail: "如果画面倒置难以操作，请按 Esc 键或点击「立即还原」，倒计时结束后将自动恢复为 \(previousDegrees)°。"
            ) { [weak self] in
                guard let self else { return }
                _ = displayManager.setRotation(degrees: previousDegrees, for: display.id)
                self.refreshDisplays(probeDDC: false)
                self.displayMessage = "已恢复屏幕方向为 \(previousDegrees)°。"
            }
        }
    }

    func previewUnderscan(_ ratio: Double, for display: DisplayInfo) {
        _ = displayManager?.setUnderscan(ratio, for: display.id)
    }

    func setUnderscan(_ ratio: Double, for display: DisplayInfo) {
        guard let displayManager else { return }
        if !displayManager.setUnderscan(ratio, for: display.id) {
            displayMessage = "设置欠扫描比例失败，当前显示输出可能不支持。"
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

    /// 拖动色温/Gamma/精细图像滑块期间仅写入色彩查找表，不刷新观察状态也不写入磁盘
    func previewColorAdjustment(
        for display: DisplayInfo,
        kelvin: Double? = nil,
        gamma: Double? = nil
    ) {
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        if let kelvin { pref.colorTemperatureKelvin = kelvin }
        if let gamma { pref.gammaAdjust = gamma }
        let output = resolveColorOutput(for: display, preferenceOverride: pref)
        displayManager?.applyResolvedColorOutput(output, for: display)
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
        }
        recomputeAllDisplayColors()
    }

    func previewImageAdjustment(for display: DisplayInfo, _ mutate: (inout ImageAdjustmentPreference) -> Void) {
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        mutate(&pref.imageAdjustment)
        let output = resolveColorOutput(for: display, preferenceOverride: pref)
        displayManager?.applyResolvedColorOutput(output, for: display)
    }

    func updateImageAdjustment(for display: DisplayInfo, _ mutate: (inout ImageAdjustmentPreference) -> Void) {
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        mutate(&pref.imageAdjustment)
        configuration.displayPreferences[display.storageKey] = pref
        scheduleSaveConfiguration()
        recomputeAllDisplayColors()
    }

    func resetColor(for display: DisplayInfo) {
        displayMessage = nil
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        pref.colorAdjustEnabled = false
        pref.colorTemperatureKelvin = ColorTemperatureMath.neutralKelvin
        pref.gammaAdjust = 1.0
        pref.imageAdjustment = ImageAdjustmentPreference()
        configuration.displayPreferences[display.storageKey] = pref
        configuration.ambientCamera.aiAnchorByDisplay.removeValue(forKey: display.storageKey)
        configuration.ambientCamera.manualBrightnessBiasByDisplay.removeValue(forKey: display.storageKey)
        saveConfiguration()

        if let idx = displays.firstIndex(where: { $0.id == display.id }) {
            displays[idx].colorAdjustEnabled = false
            displays[idx].colorTemperatureKelvin = ColorTemperatureMath.neutralKelvin
            displays[idx].gammaAdjust = 1.0
            displayManager?.resetColor(for: displays[idx])
        }
        recomputeAllDisplayColors()
        loadColorProfilesIfNeeded(for: display.id, force: true)
    }

    // MARK: - 定时护眼 · 日照定位 · 摄像头原彩 · 按 App 调色 · 高级 DDC · MiniMax AI

    func refreshSolarSchedule() {
        solarSchedule = SolarLightingEngine.schedule(location: configuration.solarLocation)
    }

    func updateSolarLocation(_ mutate: (inout SolarLocationPreference) -> Void) {
        mutate(&configuration.solarLocation)
        refreshSolarSchedule()
        saveConfiguration()
        syncEyeCareTimer()
        recomputeAllDisplayColors(animated: true)
    }

    func detectCurrentLocation() async {
        guard !isDetectingLocation else { return }
        isDetectingLocation = true
        locationStatusMessage = nil
        defer { isDetectingLocation = false }

        do {
            let detected = try await locationGeoService.detectCurrentLocation()
            configuration.solarLocation.cityName = detected.cityName
            configuration.solarLocation.latitude = detected.latitude
            configuration.solarLocation.longitude = detected.longitude
            configuration.solarLocation.lastAutoLocatedAt = Date()
            refreshSolarSchedule()
            saveConfiguration()
            recomputeAllDisplayColors(animated: true)
            locationStatusMessage = "已通过\(detected.sourceLabel)校准为「\(detected.cityName)」（\(String(format: "%.2f°, %.2f°", detected.latitude, detected.longitude))）。"
        } catch {
            locationStatusMessage = error.localizedDescription
        }
    }

    func updateEyeCare(_ mutate: (inout EyeCareSchedulePreference) -> Void) {
        mutate(&configuration.eyeCare)
        saveConfiguration()
        syncEyeCareTimer()
        recomputeAllDisplayColors(animated: true)
    }

    func refreshAvailableCameras() {
        availableCameras = AmbientLightCameraService.availableCameras(includeContinuity: false)
    }

    func refreshMiniMaxKeyStatus() {
        miniMaxAPIKeyConfigured = KeychainStore.hasAPIKey()
    }

    func setAmbientCameraEnabled(_ enabled: Bool) async {
        ambientCameraMessage = nil
        if enabled {
            let granted = await AmbientLightCameraService.requestAccess()
            refreshAvailableCameras()
            guard granted else {
                configuration.ambientCamera.enabled = false
                latestAmbientReading = nil
                ambientHysteresis.reset()
                saveConfiguration()
                ambientCameraMessage = AmbientCameraError.permissionDenied.localizedDescription
                syncAmbientCameraService()
                recomputeAllDisplayColors(animated: true)
                return
            }
            if availableCameras.isEmpty {
                configuration.ambientCamera.enabled = false
                latestAmbientReading = nil
                ambientHysteresis.reset()
                saveConfiguration()
                ambientCameraMessage = AmbientCameraError.noPhysicalCamera.localizedDescription
                syncAmbientCameraService()
                recomputeAllDisplayColors(animated: true)
                return
            }
        } else {
            latestAmbientReading = nil
            ambientHysteresis.reset()
        }
        configuration.ambientCamera.enabled = enabled
        saveConfiguration()
        syncAmbientCameraService()
        recomputeAllDisplayColors(animated: true)
    }

    func updateAmbientCamera(_ mutate: (inout AmbientCameraPreference) -> Void) {
        mutate(&configuration.ambientCamera)
        saveConfiguration()
        syncAmbientCameraService()
        recomputeAllDisplayColors(animated: true)
    }

    func triggerAmbientSampleOnce() {
        ambientCameraMessage = nil
        ambientCameraService.sampleOnce(
            preferredCameraUniqueID: configuration.ambientCamera.preferredCameraUniqueID,
            calibration: configuration.ambientCamera.calibration
        ) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.handleAmbientSampleResult(result, forceApply: true)
            }
        }
    }

    func calibrateAmbientCamera() async {
        guard !isCalibratingCamera else { return }
        isCalibratingCamera = true
        ambientCameraMessage = nil
        defer { isCalibratingCamera = false }

        let granted = await AmbientLightCameraService.requestAccess()
        refreshAvailableCameras()
        guard granted else {
            ambientCameraMessage = AmbientCameraError.permissionDenied.localizedDescription
            return
        }
        guard !availableCameras.isEmpty else {
            ambientCameraMessage = AmbientCameraError.noPhysicalCamera.localizedDescription
            return
        }

        let preferredID = configuration.ambientCamera.preferredCameraUniqueID
        let result: Result<CameraCalibrationProfile, Error> = await withCheckedContinuation { continuation in
            ambientCameraService.calibrateNeutralBaseline(preferredCameraUniqueID: preferredID) { res in
                continuation.resume(returning: res)
            }
        }

        switch result {
        case .success(let profile):
            configuration.ambientCamera.calibration = profile
            ambientHysteresis.reset()
            saveConfiguration()
            ambientCameraService.updateCalibration(profile)
            ambientCameraMessage = String(
                format: "已完成顶光中性校准（通道修正 %.2f / %.2f / %.2f）。",
                profile.gainR,
                profile.gainG,
                profile.gainB
            )
            triggerAmbientSampleOnce()
        case .failure(let error):
            ambientCameraMessage = "顶光校准失败：\(error.localizedDescription)"
        }
    }

    private func sampleAmbientOnceAsync() async -> AmbientLightReading? {
        let preferredID = configuration.ambientCamera.preferredCameraUniqueID
        let calibration = configuration.ambientCamera.calibration
        let result: Result<AmbientLightReading, Error> = await withCheckedContinuation { continuation in
            ambientCameraService.sampleOnce(
                preferredCameraUniqueID: preferredID,
                calibration: calibration
            ) { res in
                continuation.resume(returning: res)
            }
        }
        switch result {
        case .success(let reading):
            latestAmbientReading = reading
            return reading
        case .failure(let error):
            ambientCameraMessage = error.localizedDescription
            return latestAmbientReading
        }
    }

    func addPerAppColorRule(_ rule: PerAppColorRule) {
        configuration.perAppColorRules.removeAll {
            $0.bundleID.caseInsensitiveCompare(rule.bundleID) == .orderedSame
        }
        configuration.perAppColorRules.append(rule)
        saveConfiguration()
        syncAppColorController()
        recomputeAllDisplayColors()
    }

    func updatePerAppColorRule(id: UUID, _ mutate: (inout PerAppColorRule) -> Void) {
        guard let idx = configuration.perAppColorRules.firstIndex(where: { $0.id == id }) else { return }
        mutate(&configuration.perAppColorRules[idx])
        saveConfiguration()
        syncAppColorController()
        recomputeAllDisplayColors()
    }

    func removePerAppColorRule(id: UUID) {
        configuration.perAppColorRules.removeAll { $0.id == id }
        saveConfiguration()
        syncAppColorController()
        recomputeAllDisplayColors()
    }

    func loadDDCAdvancedState(for display: DisplayInfo) {
        guard !display.isBuiltIn, let displayManager else { return }
        displayManager.readDDCAdvancedState(for: display.id) { [weak self] state in
            Task { @MainActor [weak self] in
                self?.ddcAdvancedByDisplay[display.id] = state
            }
        }
    }

    func previewDDCValue(code: UInt8, value: Double, for display: DisplayInfo) {
        displayManager?.setDDCValue(code: code, normalizedValue: value, for: display.id, commit: false)
    }

    func commitDDCValue(code: UInt8, value: Double, for display: DisplayInfo, updateState: (inout DDCAdvancedState) -> Void) {
        displayManager?.setDDCValue(code: code, normalizedValue: value, for: display.id, commit: true)
        var current = ddcAdvancedByDisplay[display.id] ?? DDCAdvancedState()
        updateState(&current)
        ddcAdvancedByDisplay[display.id] = current
    }

    func selectDDCInputSource(_ vcpValue: UInt16, for display: DisplayInfo) {
        displayMessage = nil
        displayManager?.selectDDCInputSource(vcpValue, for: display.id) { [weak self] ok in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if ok {
                    var current = self.ddcAdvancedByDisplay[display.id] ?? DDCAdvancedState()
                    current.currentInputSource = vcpValue
                    self.ddcAdvancedByDisplay[display.id] = current
                    self.displayMessage = "已向 \(display.name) 发送切换输入源指令（0x\(String(vcpValue, radix: 16).uppercased())）。"
                } else {
                    self.displayMessage = "显示器未响应 DDC 输入源切换指令（部分型号或转接线可能禁用 0x60）。"
                }
            }
        }
    }

    func addCustomInputSource(name: String, vcpValue: UInt16, for display: DisplayInfo) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        pref.customInputSources.append(CustomInputSourceItem(name: trimmed, vcpValue: vcpValue))
        configuration.displayPreferences[display.storageKey] = pref
        saveConfiguration()
    }

    func removeCustomInputSource(id: UUID, for display: DisplayInfo) {
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        pref.customInputSources.removeAll { $0.id == id }
        configuration.displayPreferences[display.storageKey] = pref
        saveConfiguration()
    }

    func setDDCPowerMode(_ value: UInt16, for display: DisplayInfo) {
        displayMessage = nil
        displayManager?.setDDCPowerMode(value, for: display.id) { [weak self] ok in
            Task { @MainActor [weak self] in
                if !ok {
                    self?.displayMessage = "该外接显示器未响应电源控制 DDC（0xD6）。"
                }
            }
        }
    }

    func performDDCFactoryReset(for display: DisplayInfo) {
        displayMessage = nil
        displayManager?.performDDCFactoryReset(for: display.id) { [weak self] ok in
            Task { @MainActor [weak self] in
                self?.displayMessage = ok
                    ? "已向 \(display.name) 下发硬件出厂重置指令。"
                    : "显示器未响应出厂重置 DDC（0x04）。"
            }
        }
    }

    // MARK: - MiniMax AI 智能调色助手

    func saveMiniMaxAPIKey(_ rawKey: String) {
        miniMaxMessage = nil
        do {
            try KeychainStore.saveAPIKey(rawKey)
            miniMaxAPIKeyConfigured = KeychainStore.hasAPIKey()
            miniMaxMessage = miniMaxAPIKeyConfigured ? "MiniMax API Key 已安全保存至系统 Keychain。" : "已清除本地保存的 API Key。"
        } catch {
            miniMaxMessage = error.localizedDescription
        }
    }

    func clearMiniMaxAPIKey() {
        miniMaxMessage = nil
        do {
            try KeychainStore.deleteAPIKey()
            miniMaxAPIKeyConfigured = false
            miniMaxMessage = "已从系统 Keychain 移除 MiniMax API Key。"
        } catch {
            miniMaxMessage = error.localizedDescription
        }
    }

    func updateMiniMaxPreference(_ mutate: (inout MiniMaxPreference) -> Void) {
        mutate(&configuration.miniMax)
        saveConfiguration()
    }

    func analyzeDisplayColorWithMiniMax(for display: DisplayInfo, userIntent: String) async {
        guard !isAnalyzingMiniMax else { return }
        isAnalyzingMiniMax = true
        miniMaxMessage = nil
        defer { isAnalyzingMiniMax = false }

        var ambientForPrompt: AmbientLightReading? = nil
        if configuration.ambientCamera.enabled {
            let isStale = latestAmbientReading.map { Date().timeIntervalSince($0.timestamp) > 15.0 } ?? true
            ambientForPrompt = isStale ? await sampleAmbientOnceAsync() : latestAmbientReading
        }

        let displayPref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()

        do {
            let recommendation = try await MiniMaxColorAdvisorService.analyzeAndRecommend(
                preference: configuration.miniMax,
                display: display,
                displayPreference: displayPref,
                frontmostAppName: activeFrontmostAppName,
                ambientReading: ambientForPrompt,
                solarLocation: configuration.solarLocation,
                userIntent: userIntent
            )
            miniMaxRecommendation = recommendation
        } catch {
            miniMaxMessage = error.localizedDescription
        }
    }

    func applyMiniMaxRecommendation(_ rec: AIColorRecommendation, for display: DisplayInfo) {
        var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        pref.colorAdjustEnabled = true
        pref.colorTemperatureKelvin = rec.colorTemperatureKelvin
        pref.gammaAdjust = rec.gamma
        pref.imageAdjustment.contrast = rec.contrast
        pref.imageAdjustment.gainRed = rec.gainRed
        pref.imageAdjustment.gainGreen = rec.gainGreen
        pref.imageAdjustment.gainBlue = rec.gainBlue
        configuration.displayPreferences[display.storageKey] = pref

        let solarTarget = configuration.solarLocation.enabled
            ? SolarLightingEngine.lightingTarget(location: configuration.solarLocation)
            : nil
        let anchorReading = configuration.ambientCamera.enabled ? (ambientHysteresis.committedReading ?? latestAmbientReading) : nil
        let anchorKelvin = anchorReading.map {
            AmbientAdaptationMath.fusedAmbientKelvin(
                reading: $0,
                solarTarget: solarTarget,
                allowCoolShiftAbove6500K: configuration.ambientCamera.allowCoolShiftAbove6500K
            )
        }
        configuration.ambientCamera.aiAnchorByDisplay[display.storageKey] = AIAdaptationAnchor(
            displayStorageKey: display.storageKey,
            targetBrightness: rec.brightness,
            targetKelvin: rec.colorTemperatureKelvin,
            anchorAmbientLuma: anchorReading?.luma,
            anchorAmbientKelvin: anchorKelvin
        )
        configuration.ambientCamera.manualBrightnessBiasByDisplay[display.storageKey] = 0.0

        setBrightness(rec.brightness, for: display, isAutomatic: true)
        saveConfiguration()
        recomputeAllDisplayColors(animated: true)
        displayMessage = "已应用 MiniMax AI 推荐调色（\(Int(rec.colorTemperatureKelvin.rounded()))K · 亮度 \(Int((rec.brightness * 100).rounded()))%），后续环境跟踪将围绕此方案锚定微调。"
    }

    func clearAIAnchor(for display: DisplayInfo) {
        configuration.ambientCamera.aiAnchorByDisplay.removeValue(forKey: display.storageKey)
        saveConfiguration()
        recomputeAllDisplayColors(animated: true)
    }

    func aiContextSummaryText() -> String {
        let solarText: String
        if configuration.solarLocation.enabled {
            solarText = "\(solarSchedule.cityName)·\(solarSchedule.phase.title)"
        } else {
            solarText = "本地时间"
        }

        let camText: String
        if configuration.ambientCamera.enabled {
            camText = configuration.ambientCamera.calibration != nil ? "已校准顶光" : "实时顶光(未校准)"
        } else {
            camText = "未开摄像头"
        }
        return "本次参考：\(solarText) + \(camText)"
    }

    func saveMiniMaxRecommendationAsAppRule(
        _ rec: AIColorRecommendation,
        bundleID: String,
        appName: String
    ) {
        let adj = ImageAdjustmentPreference(
            contrast: rec.contrast,
            gain: 1.0,
            gamma: rec.gamma,
            gainRed: rec.gainRed,
            gainGreen: rec.gainGreen,
            gainBlue: rec.gainBlue
        )
        let rule = PerAppColorRule(
            bundleID: bundleID,
            appName: appName,
            enabled: true,
            mode: .custom,
            colorTemperatureKelvin: rec.colorTemperatureKelvin,
            brightnessOffset: 0.0,
            imageAdjustment: adj
        )
        addPerAppColorRule(rule)
        miniMaxMessage = "已保存为「\(appName)」的专属调色规则。"
    }

    private func resolveColorOutput(
        for display: DisplayInfo,
        preferenceOverride: DisplayPreference? = nil,
        brightnessOverride: Double? = nil
    ) -> EffectiveColorOutput {
        let pref = preferenceOverride ?? configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        let activeBrightness = brightnessOverride ?? display.brightness
        let swBrightness: Double = {
            switch display.brightnessMode {
            case .native, .ddc:
                return 1.0
            case .combined:
                return CombinedBrightnessMath.decompose(activeBrightness).softwareBrightness
            case .software:
                return min(max(activeBrightness, ColorTemperatureMath.minSoftwareBrightness), 1.0)
            }
        }()

        let effectiveAmbient = configuration.ambientCamera.enabled
            ? (ambientHysteresis.committedReading ?? latestAmbientReading)
            : nil

        return ColorPipelineEngine.resolve(
            displayPreference: pref,
            effectiveSoftwareBrightness: swBrightness,
            eyeCare: configuration.eyeCare,
            ambientCamera: configuration.ambientCamera,
            ambientReading: effectiveAmbient,
            frontmostBundleID: activeFrontmostBundleID,
            perAppRules: configuration.perAppColorRules,
            solarLocation: configuration.solarLocation,
            aiAnchor: configuration.ambientCamera.aiAnchorByDisplay[display.storageKey]
        )
    }

    func recomputeAllDisplayColors(animated: Bool = false) {
        guard let displayManager else { return }
        var updatedSources: [CGDirectDisplayID: EffectiveColorSource] = [:]
        for display in displays {
            let output = resolveColorOutput(for: display)
            displayManager.applyResolvedColorOutput(output, for: display, animated: animated)
            updatedSources[display.id] = output.source
        }
        if updatedSources != activeColorSourceByDisplay {
            activeColorSourceByDisplay = updatedSources
        }
    }

    private func syncEyeCareTimer() {
        eyeCareTimer?.invalidate()
        eyeCareTimer = nil
        let needsMinuteTick = (configuration.eyeCare.enabled && configuration.eyeCare.scheduleEnabled)
            || configuration.solarLocation.enabled
        if needsMinuteTick {
            eyeCareTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refreshSolarSchedule()
                    self.recomputeAllDisplayColors(animated: true)
                }
            }
        }
    }

    private func syncAppColorController() {
        let hasActiveRules = configuration.perAppColorRules.contains(where: \.enabled)
        appColorController?.updateMonitoring(enabled: hasActiveRules)
        if hasActiveRules, let front = appColorController?.refreshFrontmostNow() {
            activeFrontmostBundleID = front.bundleID
            activeFrontmostAppName = front.appName
        } else {
            activeFrontmostBundleID = nil
            activeFrontmostAppName = nil
        }
    }

    private func syncAmbientCameraService() {
        guard configuration.ambientCamera.enabled else {
            ambientCameraService.stop()
            return
        }
        refreshAvailableCameras()
        ambientCameraService.start(
            intervalSeconds: configuration.ambientCamera.sampleIntervalSeconds,
            mode: configuration.ambientCamera.samplingMode,
            preferredCameraUniqueID: configuration.ambientCamera.preferredCameraUniqueID,
            calibration: configuration.ambientCamera.calibration
        ) { [weak self] result in
            Task { @MainActor [weak self] in
                self?.handleAmbientSampleResult(result, forceApply: false)
            }
        }
    }

    private func handleAmbientSampleResult(_ result: Result<AmbientLightReading, Error>, forceApply: Bool) {
        switch result {
        case .success(let reading):
            latestAmbientReading = reading
            ambientCameraMessage = nil
            let (committed, didChange) = ambientHysteresis.ingest(reading, forceCommit: forceApply)
            ambientCameraService.reportStability(changed: didChange || forceApply)

            guard didChange || forceApply else {
                return
            }

            let isColorAccurateAppActive: Bool = {
                guard let bid = activeFrontmostBundleID else { return false }
                return configuration.perAppColorRules.contains {
                    $0.enabled && $0.mode == .colorAccuratePassthrough && $0.bundleID.caseInsensitiveCompare(bid) == .orderedSame
                }
            }()
            if !isColorAccurateAppActive,
               (configuration.ambientCamera.enabled || forceApply),
               configuration.ambientCamera.autoBrightnessEnabled {
                for display in displays {
                    let anchor = configuration.ambientCamera.aiAnchorByDisplay[display.storageKey]
                    let manualBias = configuration.ambientCamera.manualBrightnessBiasByDisplay[display.storageKey] ?? 0.0
                    let target = AmbientAdaptationMath.recommendedBrightness(
                        luma: committed.luma,
                        currentBrightness: display.brightness,
                        sensitivity: configuration.ambientCamera.brightnessSensitivity,
                        deadband: 0.06,
                        manualBias: manualBias,
                        aiAnchor: anchor
                    )
                    if abs(target - display.brightness) >= 0.02 {
                        setBrightness(target, for: display, isAutomatic: true)
                    }
                }
            }
            recomputeAllDisplayColors(animated: true)
        case .failure(let error):
            ambientCameraMessage = error.localizedDescription
        }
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

    // MARK: - 温控风扇控制

    var isFanControlSupported: Bool {
        fanSnapshot.capability.isFanControlSupported
    }

    func refreshFanTelemetry() {
        fanService?.refreshNow()
    }

    func installFanHelper() async {
        guard isFanControlSupported, !fanBusy, let fanService else { return }
        fanBusy = true
        fanMessage = nil
        defer { fanBusy = false }

        do {
            try await fanService.installHelper()
            fanMessage = "温控特权助手已安装并激活。"
        } catch {
            fanMessage = error.localizedDescription
        }
    }

    func uninstallFanHelper() async {
        guard !fanBusy, let fanService else { return }
        fanBusy = true
        fanMessage = nil
        defer { fanBusy = false }

        do {
            try await fanService.uninstallHelper()
            configuration.fanControl.activePresetID = BuiltInFanPreset.auto.rawValue
            configuration.fanControl.fanModes = [:]
            saveConfiguration()
            syncFanService(forceEvaluate: false)
            fanMessage = "已恢复系统自动控温并卸载温控助手。"
        } catch {
            fanMessage = error.localizedDescription
        }
    }

    func applyFanPreset(id: String) {
        guard isFanControlSupported else { return }
        fanMessage = nil
        let fanCount = fanSnapshot.fans.count

        if let builtIn = BuiltInFanPreset(rawValue: id) {
            configuration.fanControl.activePresetID = builtIn.rawValue
            configuration.fanControl.fanModes = builtIn.makeFanModes(
                fanCount: fanCount,
                stopBelowStart: configuration.fanControl.stopFansBelowStartTemp
            )
        } else if let custom = configuration.fanControl.customPresets.first(where: { $0.id == id }) {
            configuration.fanControl.activePresetID = custom.id
            configuration.fanControl.fanModes = custom.fanModes
            syncGlobalStopBelowStartIfConsistent(from: Array(custom.fanModes.values))
        } else {
            return
        }

        saveConfiguration()
        syncFanService(forceEvaluate: true)
    }

    func setFanMode(_ mode: FanControlMode, forFanIndex fanIndex: Int, applyToAll: Bool = false) {
        guard isFanControlSupported else { return }
        fanMessage = nil

        if applyToAll {
            for fan in fanSnapshot.fans {
                configuration.fanControl.setMode(mode, forFanIndex: fan.hardware.index)
            }
        } else {
            configuration.fanControl.setMode(mode, forFanIndex: fanIndex)
        }

        if !configuration.fanControl.hasAnyActiveManualMode(fanCount: fanSnapshot.fans.count) {
            configuration.fanControl.activePresetID = BuiltInFanPreset.auto.rawValue
        } else {
            configuration.fanControl.activePresetID = FanControlPreference.customPresetSentinelID
            let activeModes = fanSnapshot.fans.map { configuration.fanControl.mode(forFanIndex: $0.hardware.index) }
            syncGlobalStopBelowStartIfConsistent(
                from: activeModes.isEmpty ? Array(configuration.fanControl.fanModes.values) : activeModes
            )
        }

        saveConfiguration()
        syncFanService(forceEvaluate: true)
    }

    func setFanStopBelowStartTemp(_ enabled: Bool) {
        configuration.fanControl.stopFansBelowStartTemp = enabled
        for (key, mode) in configuration.fanControl.fanModes {
            if case .sensorBased(let sensorID, let start, let maxT, let curve, _) = mode {
                configuration.fanControl.fanModes[key] = .sensorBased(
                    sensorID: sensorID,
                    startTempC: start,
                    maxTempC: maxT,
                    curve: curve,
                    stopBelowStart: enabled
                )
            }
        }
        saveConfiguration()
        syncFanService(forceEvaluate: true)
    }

    private func syncGlobalStopBelowStartIfConsistent(from modes: [FanControlMode]) {
        let stopValues: [Bool] = modes.compactMap { mode in
            if case .sensorBased(_, _, _, _, let stopBelowStart) = mode {
                return stopBelowStart
            }
            return nil
        }
        guard let first = stopValues.first, stopValues.allSatisfy({ $0 == first }) else { return }
        configuration.fanControl.stopFansBelowStartTemp = first
    }

    func restoreAllFansToAuto() {
        guard isFanControlSupported else { return }
        fanMessage = nil
        configuration.fanControl.activePresetID = BuiltInFanPreset.auto.rawValue
        var autoModes: [String: FanControlMode] = [:]
        for fan in fanSnapshot.fans {
            autoModes[String(fan.hardware.index)] = .auto
        }
        configuration.fanControl.fanModes = autoModes
        saveConfiguration()
        syncFanService(forceEvaluate: true)
    }

    func saveCustomFanPreset(name: String) {
        guard isFanControlSupported else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var snapshotModes: [String: FanControlMode] = [:]
        for fan in fanSnapshot.fans {
            snapshotModes[String(fan.hardware.index)] = configuration.fanControl.mode(forFanIndex: fan.hardware.index)
        }

        let preset = CustomFanPreset(name: trimmed, fanModes: snapshotModes)
        configuration.fanControl.customPresets.append(preset)
        configuration.fanControl.activePresetID = preset.id
        saveConfiguration()
    }

    func deleteCustomFanPreset(id: String) {
        configuration.fanControl.customPresets.removeAll { $0.id == id }
        if configuration.fanControl.activePresetID == id {
            configuration.fanControl.activePresetID = FanControlPreference.customPresetSentinelID
        }
        saveConfiguration()
    }

    func setFanRestoreAutoOnQuit(_ enabled: Bool) {
        configuration.fanControl.restoreAutoOnQuit = enabled
        saveConfiguration()
    }

    func setFanShowInMenuBar(_ enabled: Bool) {
        configuration.fanControl.showInMenuBarPopover = enabled
        saveConfiguration()
    }

    func sensorDisplayName(for sensorID: String) -> String {
        if let match = fanSnapshot.sensors.first(where: { $0.id == sensorID }) {
            return match.name
        }
        if sensorID == ThermalSensorID.cpuAverage {
            return "CPU Core Average"
        }
        if sensorID == ThermalSensorID.gpuAverage {
            return "GPU Clusters Average"
        }
        return sensorID
    }

    private func syncFanService(forceEvaluate: Bool) {
        fanService?.updateState(
            preference: configuration.fanControl,
            isUIVisible: isSettingsWindowOpen || isMenuPopoverOpen,
            forceEvaluate: forceEvaluate
        )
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
