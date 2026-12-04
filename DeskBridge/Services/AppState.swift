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
    private(set) var hasRecovery = false
    private(set) var recoveryDevice: DeviceIdentity?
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
    @ObservationIgnored private let updater = AppUpdater()
    @ObservationIgnored private var pendingSaveWorkItem: DispatchWorkItem?
    @ObservationIgnored private var loadingColorProfileDisplayIDs = Set<CGDirectDisplayID>()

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
                self?.refreshAll()
            }
        }

        refreshAll()
        recoverOnStart()
        syncMouseController()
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

    var keyboardStatus: String {
        if errorMessage != nil { return "异常" }
        if mappingActive { return "已应用（待按键验证）" }
        if hasRecovery { return "恢复待处理" }
        if devices.isEmpty { return "未检测到键盘" }
        if devices.allSatisfy({ $0.builtIn == true }) { return "未连接外接键盘" }
        return "已暂停"
    }

    var mappingReason: String {
        if let mappingMessage { return mappingMessage }
        if mappingActive { return "映射已写入目标设备；请验证 Alt、Win、Ctrl 和内置键盘。" }
        guard let device = selectedDevice, let identity = device.matchingIdentity else {
            return "请选择可识别的外接键盘。"
        }
        guard identity.isCompatibleGroup(in: devices) else {
            return "设备标识不唯一，不能启用映射。"
        }
        return "可启用 Mac 键位布局：Alt 为 Command，Win 为 Option，Ctrl 保持 Control。"
    }

    var canApplyKeyboard: Bool {
        guard !mappingActive, !mappingBusy, !hasRecovery,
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
        flushPendingSave()
        if hasRecovery {
            do {
                try transaction.restore()
                mappingActive = false
                mappingMessage = nil
                refreshRecoveryState()
            } catch {
                mappingMessage = "退出前恢复键盘映射失败：\(error.localizedDescription)"
                refreshRecoveryState()
                return false
            }
        }
        mouseController.shutdown()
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
        if mappingActive && selectedDevice == nil {
            mappingActive = false
            mappingMessage = "键盘已断开；恢复记录已保留，请重新连接后暂停映射。"
        }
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
        mappingMessage = nil
        saveConfiguration()
    }

    func applyWindowsKeyboard() {
        guard canApplyKeyboard, let identity = selectedDevice?.matchingIdentity else { return }
        mappingBusy = true
        let tx = transaction
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<Void, Error> = Result {
                try tx.apply(device: identity, mappings: KeyboardMode.windows.mappings)
            }
            await MainActor.run {
                guard let self else { return }
                self.mappingBusy = false
                switch result {
                case .success:
                    self.mappingActive = true
                    self.mappingMessage = nil
                case .failure(let error):
                    self.mappingMessage = "无法启用映射：\(error.localizedDescription)"
                }
                self.refreshRecoveryState()
            }
        }
    }

    func restoreKeyboardMapping() {
        guard !mappingBusy else { return }
        mappingBusy = true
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
                    self.mappingMessage = nil
                case .failure(let error):
                    self.mappingMessage = "无法恢复映射：\(error.localizedDescription)"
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
            mappingMessage = "已清除离线设备的历史恢复记录，现在可选择键盘并启用映射。"
        } catch {
            mappingMessage = "无法清除恢复记录：\(error.localizedDescription)"
        }
        refreshRecoveryState()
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
            mouseMessage = "请在系统设置 → 隐私与安全性 → 辅助功能中允许 DeskBridge，以接管外接鼠标滚轮（仅监听滚轮，不监听键盘）。"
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

    /// 拖动滑块期间实时预览亮度，不触发 `displays` 观测数组重建与磁盘写盘
    func previewBrightness(_ value: Double, for display: DisplayInfo) {
        guard let displayManager else { return }
        let currentPref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        let updatedPref = displayManager.setBrightness(value, for: display, preference: currentPref)
        if updatedPref != currentPref {
            configuration.displayPreferences[display.storageKey] = updatedPref
        }
    }

    func setBrightness(_ value: Double, for display: DisplayInfo) {
        guard let displayManager else { return }
        let currentPref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
        let updatedPref = displayManager.setBrightness(value, for: display, preference: currentPref)
        if let idx = displays.firstIndex(where: { $0.id == display.id }),
           abs(displays[idx].brightness - value) > 0.0005 {
            displays[idx].brightness = value
        }
        if updatedPref != currentPref {
            configuration.displayPreferences[display.storageKey] = updatedPref
            scheduleSaveConfiguration()
        }
    }

    /// 拖动滑块期间实时预览 DDC 硬件对比度，不触发主视图高频重建
    func previewDDCContrast(_ value: Double, for display: DisplayInfo) {
        displayManager?.setDDCContrast(value, for: display.id)
    }

    func setDDCContrast(_ value: Double, for display: DisplayInfo) {
        displayManager?.setDDCContrast(value, for: display.id)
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

    /// 保持用户原有分辨率不变（如 2560×1440），原地开启系统原生 2× HiDPI
    func enableInPlaceNativeHiDPI(for display: DisplayInfo) async {
        guard !isApplyingDisplayAction, let displayManager else { return }
        isApplyingDisplayAction = true
        displayMessage = nil
        defer { isApplyingDisplayAction = false }

        do {
            let msg = try await displayManager.enableInPlaceNativeHiDPI(for: display)
            var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
            pref.hiDPIEnabled = true
            pref.preferredHiDPIWidth = display.inPlaceTargetWidth
            pref.preferredHiDPIHeight = display.inPlaceTargetHeight
            configuration.displayPreferences[display.storageKey] = pref
            saveConfiguration()
            refreshDisplays(probeDDC: false)
            displayMessage = msg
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
            let msg = try await displayManager.softReconnectAndActivateInPlaceHiDPI(for: display)
            refreshDisplays(probeDDC: false)
            displayMessage = msg
        } catch {
            displayMessage = error.localizedDescription
        }
    }

    func applyHiDPIPreset(_ preset: HiDPIPreset, for display: DisplayInfo) {
        guard !isApplyingDisplayAction else { return }
        isApplyingDisplayAction = true
        defer { isApplyingDisplayAction = false }

        displayMessage = nil
        guard let displayManager else { return }
        if displayManager.applyHiDPIPreset(preset, for: display) {
            var pref = configuration.displayPreferences[display.storageKey] ?? DisplayPreference()
            pref.hiDPIEnabled = true
            pref.preferredHiDPIWidth = preset.logicalWidth
            pref.preferredHiDPIHeight = preset.logicalHeight
            configuration.displayPreferences[display.storageKey] = pref
            saveConfiguration()
            refreshDisplays(probeDDC: false)
        } else {
            displayMessage = "切换至 \(preset.logicalWidth) × \(preset.logicalHeight) 原生 HiDPI 未成功，硬件带宽可能不支持该档位。"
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
                let msg = try await displayManager.softReconnectAndActivateInPlaceHiDPI(for: display)
                refreshDisplays(probeDDC: false)
                displayMessage = msg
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
