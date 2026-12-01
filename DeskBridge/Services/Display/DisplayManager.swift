import AppKit
import CoreGraphics
import Foundation

final class DisplayManager {
    private typealias DisplayServicesCanChangeFn = @convention(c) (CGDirectDisplayID) -> Bool
    private typealias DisplayServicesGetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias DisplayServicesSetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private let ddcController = DDCController()
    private let colorService = DisplayColorService()
    private let virtualHiDPIManager = VirtualHiDPIManager()
    private let overrideService = NativeHiDPIOverrideService()

    private let canChangeBrightnessFn: DisplayServicesCanChangeFn?
    private let getBrightnessFn: DisplayServicesGetBrightnessFn?
    private let setBrightnessFn: DisplayServicesSetBrightnessFn?

    private let onDisplaysChanged: @Sendable (_ topologyChanged: Bool) -> Void
    private var reconfigDebounce: DispatchWorkItem?
    private var lastOnlineDisplayIDs: Set<CGDirectDisplayID> = []
    private var appliedColorSignature: [CGDirectDisplayID: String] = [:]
    private var autoRestoreAttempted: Set<CGDirectDisplayID> = []

    private var cachedSoftwareBrightness: [CGDirectDisplayID: Double] = [:]
    private var ddcSupportCache: [CGDirectDisplayID: Bool] = [:]
    private var ddcBrightnessCache: [CGDirectDisplayID: Double] = [:]
    private var ddcContrastCache: [CGDirectDisplayID: (supported: Bool, value: Double)] = [:]

    private static let reconfigCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
        guard let userInfo, !flags.contains(.beginConfigurationFlag) else { return }
        let manager = Unmanaged<DisplayManager>.fromOpaque(userInfo).takeUnretainedValue()
        manager.scheduleReconfigurationRefresh()
    }

    init(onDisplaysChanged: @escaping @Sendable (_ topologyChanged: Bool) -> Void) {
        self.onDisplaysChanged = onDisplaysChanged
        if let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY) {
            canChangeBrightnessFn = unsafeBitCast(dlsym(handle, "DisplayServicesCanChangeBrightness"), to: DisplayServicesCanChangeFn?.self)
            getBrightnessFn = unsafeBitCast(dlsym(handle, "DisplayServicesGetBrightness"), to: DisplayServicesGetBrightnessFn?.self)
            setBrightnessFn = unsafeBitCast(dlsym(handle, "DisplayServicesSetBrightness"), to: DisplayServicesSetBrightnessFn?.self)
        } else {
            canChangeBrightnessFn = nil
            getBrightnessFn = nil
            setBrightnessFn = nil
        }
        CGDisplayRegisterReconfigurationCallback(Self.reconfigCallback, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit {
        reconfigDebounce?.cancel()
        CGDisplayRemoveReconfigurationCallback(Self.reconfigCallback, Unmanaged.passUnretained(self).toOpaque())
    }

    private func scheduleReconfigurationRefresh() {
        reconfigDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let onlineIDs = self.fetchOnlineDisplayIDs()
            let virtualIDs = self.virtualHiDPIManager.managedVirtualDisplayIDs
            let currentPhysicalSet = Set(onlineIDs.filter {
                !virtualIDs.contains($0) && CGDisplayVendorNumber($0) != VirtualHiDPIManager.virtualVendorID
            })
            let topologyChanged = (currentPhysicalSet != self.lastOnlineDisplayIDs)
            if topologyChanged {
                self.ddcController.invalidateCache()
                self.ddcSupportCache = self.ddcSupportCache.filter { currentPhysicalSet.contains($0.key) }
                self.appliedColorSignature = self.appliedColorSignature.filter { currentPhysicalSet.contains($0.key) }
                self.autoRestoreAttempted = self.autoRestoreAttempted.intersection(currentPhysicalSet)
            }
            self.onDisplaysChanged(topologyChanged)
        }
        reconfigDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func fetchOnlineDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    func collectDisplays(
        preferences: [String: DisplayPreference],
        probeDDC: Bool,
        onDDCProbed: @escaping @Sendable (CGDirectDisplayID) -> Void
    ) -> [DisplayInfo] {
        let onlineIDs = fetchOnlineDisplayIDs()
        virtualHiDPIManager.cleanupDisconnected(onlineDisplayIDs: Set(onlineIDs))
        let virtualIDs = virtualHiDPIManager.managedVirtualDisplayIDs
        let physicalIDs = onlineIDs.filter {
            !virtualIDs.contains($0) && CGDisplayVendorNumber($0) != VirtualHiDPIManager.virtualVendorID
        }
        let physicalSet = Set(physicalIDs)
        lastOnlineDisplayIDs = physicalSet
        autoRestoreAttempted = autoRestoreAttempted.intersection(physicalSet)

        let screenNamesByID = Dictionary(
            uniqueKeysWithValues: NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, String)? in
                guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                    return nil
                }
                return (CGDirectDisplayID(number.uint32Value), screen.localizedName)
            }
        )

        var displays: [DisplayInfo] = []
        for displayID in physicalIDs {
            let activeVirtual = virtualHiDPIManager.activeInfo(for: displayID)
            let isBuiltIn = CGDisplayIsBuiltin(displayID) != 0
            let isMain = (CGDisplayIsMain(displayID) != 0)
                || (activeVirtual != nil && CGDisplayIsMain(activeVirtual!.virtualID) != 0)
            let vendor = CGDisplayVendorNumber(displayID)
            let model = CGDisplayModelNumber(displayID)
            let serial = CGDisplaySerialNumber(displayID)
            let storageKey = "\(vendor)-\(model)-\(serial)"
            let pref = preferences[storageKey] ?? DisplayPreference()
            let name = DisplayRoleClassifier.localizedDisplayName(
                rawName: screenNamesByID[displayID],
                isBuiltIn: isBuiltIn,
                displayID: displayID
            )

            let allCGModes = copyAllModes(for: displayID)
            let currentCGMode = CGDisplayCopyDisplayMode(displayID)
            let descriptors = allCGModes.map {
                DisplayModeDescriptor(
                    logicalWidth: $0.width,
                    logicalHeight: $0.height,
                    pixelWidth: $0.pixelWidth,
                    pixelHeight: $0.pixelHeight,
                    refreshRate: $0.refreshRate
                )
            }

            let resolvedNative = resolveNativePixels(modes: descriptors, fallbackMode: currentCGMode, displayID: displayID)
            let nativeSize = activeVirtual.map { (width: $0.nativePixelWidth, height: $0.nativePixelHeight) } ?? resolvedNative
            let currentDescriptor = DisplayModeDescriptor(
                logicalWidth: currentCGMode?.width ?? CGDisplayPixelsWide(displayID),
                logicalHeight: currentCGMode?.height ?? CGDisplayPixelsHigh(displayID),
                pixelWidth: currentCGMode?.pixelWidth ?? CGDisplayPixelsWide(displayID),
                pixelHeight: currentCGMode?.pixelHeight ?? CGDisplayPixelsHigh(displayID),
                refreshRate: currentCGMode?.refreshRate ?? 60.0
            )

            let evaluation = HiDPICalculator.evaluate(
                nativePixelWidth: nativeSize.width,
                nativePixelHeight: nativeSize.height,
                currentMode: currentDescriptor,
                availableModes: descriptors,
                isBuiltIn: isBuiltIn,
                customResolutions: pref.customHiDPIResolutions
            )

            let overrideStatus = isBuiltIn ? .notInstalled : overrideService.inspectStatus(vendorID: vendor, productID: model)
            let isPhysicallyMirrored = (CGDisplayIsInMirrorSet(displayID) != 0) && (activeVirtual == nil)
            let arrangementRole = DisplayRoleClassifier.classify(
                isMain: isMain,
                isPhysicallyMirrored: isPhysicallyMirrored,
                totalPhysicalDisplayCount: physicalIDs.count
            )

            let computedRefreshOptions = buildRefreshOptions(modes: allCGModes, currentMode: currentCGMode)
            let refreshOptions = (activeVirtual?.physicalRefreshOptions.isEmpty == false)
                ? activeVirtual!.physicalRefreshOptions
                : computedRefreshOptions
            let sizeMM = CGDisplayScreenSize(displayID)

            let logicalWidth = activeVirtual?.logicalWidth ?? currentDescriptor.logicalWidth
            let logicalHeight = activeVirtual?.logicalHeight ?? currentDescriptor.logicalHeight
            let backingWidth = activeVirtual.map { $0.logicalWidth * 2 } ?? currentDescriptor.pixelWidth
            let backingHeight = activeVirtual.map { $0.logicalHeight * 2 } ?? currentDescriptor.pixelHeight
            let refreshRate = activeVirtual?.refreshRate ?? currentDescriptor.refreshRate
            let isCurrentlyHiDPI = (activeVirtual != nil) || currentDescriptor.isNativeHiDPI

            let (brightnessMode, brightnessValue) = resolveBrightnessState(
                displayID: displayID,
                isBuiltIn: isBuiltIn,
                preference: pref
            )
            let contrastState = ddcContrastCache[displayID] ?? (supported: false, value: 0.5)

            if probeDDC, !isBuiltIn, ddcSupportCache[displayID] == nil {
                probeDDCCapabilities(for: displayID, onDone: onDDCProbed)
            }

            // 热插拔、唤醒或启动后自动恢复用户上次保存的 2× HiDPI 档位
            if !isBuiltIn,
               activeVirtual == nil,
               evaluation.status == .needsOverrideInjection,
               pref.hiDPIEnabled,
               !autoRestoreAttempted.contains(displayID),
               let targetPreset = resolvePreferredPreset(from: evaluation.displayablePresets, preference: pref) {
                autoRestoreAttempted.insert(displayID)
                let capturedRefreshOptions = computedRefreshOptions
                let capturedRate = currentDescriptor.refreshRate
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if (try? self.virtualHiDPIManager.enable(
                        for: displayID,
                        name: name,
                        nativePixelWidth: nativeSize.width,
                        nativePixelHeight: nativeSize.height,
                        logicalWidth: targetPreset.logicalWidth,
                        logicalHeight: targetPreset.logicalHeight,
                        refreshRate: capturedRate,
                        physicalSizeMM: sizeMM,
                        physicalRefreshOptions: capturedRefreshOptions
                    )) != nil {
                        self.onDisplaysChanged(false)
                    }
                }
            }

            let info = DisplayInfo(
                id: displayID,
                vendorID: vendor,
                modelID: model,
                storageKey: storageKey,
                name: name,
                isBuiltIn: isBuiltIn,
                isMain: isMain,
                isMirrored: isPhysicallyMirrored,
                arrangementRole: arrangementRole,
                nativePixelWidth: nativeSize.width,
                nativePixelHeight: nativeSize.height,
                logicalWidth: logicalWidth,
                logicalHeight: logicalHeight,
                backingPixelWidth: backingWidth,
                backingPixelHeight: backingHeight,
                refreshRate: refreshRate,
                physicalSizeMM: sizeMM,
                isCurrentlyHiDPI: isCurrentlyHiDPI,
                brightnessMode: brightnessMode,
                brightness: brightnessValue,
                supportsDDCContrast: contrastState.supported,
                ddcContrast: contrastState.value,
                refreshOptions: refreshOptions,
                hiDPIEvaluation: evaluation,
                virtualHiDPIActive: activeVirtual != nil,
                overrideStatus: overrideStatus,
                colorAdjustEnabled: pref.colorAdjustEnabled,
                colorTemperatureKelvin: pref.colorTemperatureKelvin,
                gammaAdjust: pref.gammaAdjust
            )
            displays.append(info)

            // 仅在软件亮度或色温配置真正变化时写入一次 LUT，避免切换分辨率或重绘时反复触发色彩表重写。
            let needsSoftwareLUT = (brightnessMode == .software && brightnessValue < 0.995) || pref.colorAdjustEnabled
            let swBrightness = (brightnessMode == .software) ? brightnessValue : 1.0
            let signature = makeColorSignature(
                needsSoftwareLUT: needsSoftwareLUT,
                softwareBrightness: swBrightness,
                preference: pref
            )
            if needsSoftwareLUT {
                if appliedColorSignature[displayID] != signature {
                    appliedColorSignature[displayID] = signature
                    colorService.applySoftwareAdjustments(
                        displayID: displayID,
                        softwareBrightness: swBrightness,
                        colorAdjustEnabled: pref.colorAdjustEnabled,
                        kelvin: pref.colorTemperatureKelvin,
                        gamma: pref.gammaAdjust
                    )
                }
            } else if appliedColorSignature.removeValue(forKey: displayID) != nil {
                colorService.applySoftwareAdjustments(
                    displayID: displayID,
                    softwareBrightness: 1.0,
                    colorAdjustEnabled: false,
                    kelvin: ColorTemperatureMath.neutralKelvin,
                    gamma: 1.0
                )
            }
        }

        return displays.sorted {
            if $0.isBuiltIn != $1.isBuiltIn { return !$0.isBuiltIn }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func setBrightness(_ value: Double, for display: DisplayInfo, preference: DisplayPreference) -> DisplayPreference {
        let clamped = min(max(value, display.brightnessMode == .software ? ColorTemperatureMath.minSoftwareBrightness : 0.0), 1.0)
        var updated = preference
        switch display.brightnessMode {
        case .native:
            if let setBrightnessFn {
                _ = setBrightnessFn(display.id, Float(clamped))
            }
        case .ddc:
            ddcBrightnessCache[display.id] = clamped
            let ddcVal = UInt16((clamped * 100.0).rounded())
            ddcController.writeVCPDebounced(displayID: display.id, code: DDCController.vcpBrightness, value: ddcVal)
        case .software:
            cachedSoftwareBrightness[display.id] = clamped
            updated.softwareBrightness = clamped
            let needsLUT = clamped < 0.995 || updated.colorAdjustEnabled
            let signature = makeColorSignature(
                needsSoftwareLUT: needsLUT,
                softwareBrightness: clamped,
                preference: updated
            )
            if needsLUT {
                appliedColorSignature[display.id] = signature
            } else {
                appliedColorSignature.removeValue(forKey: display.id)
            }
            colorService.applySoftwareAdjustments(
                displayID: display.id,
                softwareBrightness: clamped,
                colorAdjustEnabled: updated.colorAdjustEnabled,
                kelvin: updated.colorTemperatureKelvin,
                gamma: updated.gammaAdjust
            )
        }
        return updated
    }

    func setDDCContrast(_ value: Double, for displayID: CGDirectDisplayID) {
        let clamped = min(max(value, 0.0), 1.0)
        ddcContrastCache[displayID] = (true, clamped)
        let ddcVal = UInt16((clamped * 100.0).rounded())
        ddcController.writeVCPDebounced(displayID: displayID, code: DDCController.vcpContrast, value: ddcVal)
    }

    func setRefreshRate(_ rate: Double, for displayID: CGDirectDisplayID) -> Bool {
        if virtualHiDPIManager.activeInfo(for: displayID) != nil {
            return virtualHiDPIManager.updateRefreshRate(rate, for: displayID)
        }
        guard let currentMode = CGDisplayCopyDisplayMode(displayID) else { return false }
        let modes = copyAllModes(for: displayID)
        guard let target = modes
            .filter({
                $0.width == currentMode.width &&
                $0.height == currentMode.height &&
                $0.pixelWidth == currentMode.pixelWidth &&
                $0.pixelHeight == currentMode.pixelHeight
            })
            .min(by: { abs($0.refreshRate - rate) < abs($1.refreshRate - rate) }) else {
            return false
        }
        return CGDisplaySetDisplayMode(displayID, target, nil) == .success
    }

    func applyHiDPIPreset(_ preset: HiDPIPreset, for display: DisplayInfo) throws {
        autoRestoreAttempted.insert(display.id)

        // 若当前物理显示器本身已暴露该实用级原生 HiDPI 档位（如 4K/5K 屏），优先走单管线原生切换
        let modes = copyAllModes(for: display.id)
        let nativeMatches = modes.filter {
            $0.width == preset.logicalWidth &&
            $0.height == preset.logicalHeight &&
            $0.pixelWidth > $0.width &&
            HiDPICalculator.isUsableNativeHiDPI(
                mode: DisplayModeDescriptor(
                    logicalWidth: $0.width,
                    logicalHeight: $0.height,
                    pixelWidth: $0.pixelWidth,
                    pixelHeight: $0.pixelHeight,
                    refreshRate: $0.refreshRate
                ),
                nativePixelWidth: display.nativePixelWidth,
                nativePixelHeight: display.nativePixelHeight,
                isBuiltIn: display.isBuiltIn
            )
        }

        if let chosen = nativeMatches.min(by: {
            let d0 = abs($0.refreshRate - display.refreshRate)
            let d1 = abs($1.refreshRate - display.refreshRate)
            if abs(d0 - d1) < 0.5 {
                return $0.refreshRate > $1.refreshRate
            }
            return d0 < d1
        }) {
            if virtualHiDPIManager.activeInfo(for: display.id) != nil {
                virtualHiDPIManager.disable(for: display.id)
            }
            guard CGDisplaySetDisplayMode(display.id, chosen, nil) == .success else {
                throw NSError(
                    domain: "DeskBridge.Display",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "切换原生 \(preset.logicalWidth) × \(preset.logicalHeight) HiDPI 失败。"]
                )
            }
            return
        }

        // Apple Silicon 下 2K / 1080p / 带鱼屏受 DCP 硬件缓冲上限限制无原生 2× 档位，直接启用硬件加速 2× 渲染管线（秒级生效，免插拔免重启）
        try virtualHiDPIManager.enable(
            for: display.id,
            name: display.name,
            nativePixelWidth: display.nativePixelWidth,
            nativePixelHeight: display.nativePixelHeight,
            logicalWidth: preset.logicalWidth,
            logicalHeight: preset.logicalHeight,
            refreshRate: display.refreshRate,
            physicalSizeMM: display.physicalSizeMM,
            physicalRefreshOptions: display.refreshOptions
        )
    }

    func restoreNativeLoDPI(for display: DisplayInfo) -> Bool {
        autoRestoreAttempted.remove(display.id)
        if virtualHiDPIManager.activeInfo(for: display.id) != nil {
            virtualHiDPIManager.disable(for: display.id)
            _ = applyNativeOneXModeIfAvailable(for: display)
            return true
        }
        return applyNativeOneXModeIfAvailable(for: display)
    }

    private func applyNativeOneXModeIfAvailable(for display: DisplayInfo) -> Bool {
        let modes = copyAllModes(for: display.id)
        let matches = modes.filter {
            $0.width == display.nativePixelWidth &&
            $0.height == display.nativePixelHeight &&
            $0.pixelWidth == display.nativePixelWidth &&
            $0.pixelHeight == display.nativePixelHeight
        }
        guard let chosen = matches.min(by: {
            let d0 = abs($0.refreshRate - display.refreshRate)
            let d1 = abs($1.refreshRate - display.refreshRate)
            if abs(d0 - d1) < 0.5 {
                return $0.refreshRate > $1.refreshRate
            }
            return d0 < d1
        }) else {
            return false
        }
        return CGDisplaySetDisplayMode(display.id, chosen, nil) == .success
    }

    private func resolvePreferredPreset(from presets: [HiDPIPreset], preference: DisplayPreference) -> HiDPIPreset? {
        if let w = preference.preferredHiDPIWidth,
           let h = preference.preferredHiDPIHeight,
           let matched = presets.first(where: { $0.logicalWidth == w && $0.logicalHeight == h }) {
            return matched
        }
        return presets.first
    }

    func installNativeHiDPI(for display: DisplayInfo, resolutions: [CustomLogicalResolution]) async throws {
        try await overrideService.installOverride(
            vendorID: display.vendorID,
            productID: display.modelID,
            productName: display.name,
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight,
            logicalResolutions: resolutions
        )
    }

    func uninstallNativeHiDPI(for display: DisplayInfo) async throws {
        try await overrideService.uninstallOverride(vendorID: display.vendorID, productID: display.modelID)
    }

    func loadColorProfiles(for displayID: CGDirectDisplayID) -> [ColorProfileOption] {
        colorService.availableProfiles(for: displayID)
    }

    @discardableResult
    func selectColorProfile(_ profile: ColorProfileOption, for displayID: CGDirectDisplayID) -> Bool {
        colorService.setProfile(url: profile.url, for: displayID)
    }

    func applyColorAdjustment(for display: DisplayInfo, preference: DisplayPreference) {
        let swBrightness = display.brightnessMode == .software ? display.brightness : 1.0
        let needsLUT = (display.brightnessMode == .software && swBrightness < 0.995) || preference.colorAdjustEnabled
        let signature = makeColorSignature(
            needsSoftwareLUT: needsLUT,
            softwareBrightness: swBrightness,
            preference: preference
        )
        if needsLUT {
            guard appliedColorSignature[display.id] != signature else { return }
            appliedColorSignature[display.id] = signature
        } else {
            appliedColorSignature.removeValue(forKey: display.id)
        }
        colorService.applySoftwareAdjustments(
            displayID: display.id,
            softwareBrightness: swBrightness,
            colorAdjustEnabled: preference.colorAdjustEnabled,
            kelvin: preference.colorTemperatureKelvin,
            gamma: preference.gammaAdjust
        )
    }

    func resetColor(for display: DisplayInfo) {
        _ = colorService.resetProfileToFactory(for: display.id)
        appliedColorSignature.removeValue(forKey: display.id)
        let swBrightness = display.brightnessMode == .software ? display.brightness : 1.0
        colorService.applySoftwareAdjustments(
            displayID: display.id,
            softwareBrightness: swBrightness,
            colorAdjustEnabled: false,
            kelvin: ColorTemperatureMath.neutralKelvin,
            gamma: 1.0
        )
    }

    func releaseNonEssentialCaches() {
        ddcController.cancelPendingWrites()
    }

    private func makeColorSignature(
        needsSoftwareLUT: Bool,
        softwareBrightness: Double,
        preference: DisplayPreference
    ) -> String {
        "\(needsSoftwareLUT)-\(String(format: "%.3f", softwareBrightness))-\(preference.colorAdjustEnabled)-\(Int(preference.colorTemperatureKelvin))-\(String(format: "%.2f", preference.gammaAdjust))"
    }

    func shutdownCleanup() {
        virtualHiDPIManager.disableAll()
        colorService.restoreAllColorAdjustments()
    }

    private func probeDDCCapabilities(for displayID: CGDirectDisplayID, onDone: @escaping @Sendable (CGDirectDisplayID) -> Void) {
        ddcController.readVCP(displayID: displayID, code: DDCController.vcpBrightness) { [weak self] result in
            guard let self else { return }
            if let result, result.max > 0 {
                self.ddcSupportCache[displayID] = true
                self.ddcBrightnessCache[displayID] = min(max(Double(result.current) / Double(result.max), 0.0), 1.0)
                self.ddcController.readVCP(displayID: displayID, code: DDCController.vcpContrast) { contrast in
                    if let contrast, contrast.max > 0 {
                        self.ddcContrastCache[displayID] = (true, min(max(Double(contrast.current) / Double(contrast.max), 0.0), 1.0))
                    } else {
                        self.ddcContrastCache[displayID] = (false, 0.5)
                    }
                    onDone(displayID)
                }
            } else {
                self.ddcSupportCache[displayID] = false
                onDone(displayID)
            }
        }
    }

    private func resolveBrightnessState(displayID: CGDirectDisplayID, isBuiltIn: Bool, preference: DisplayPreference) -> (BrightnessControlMode, Double) {
        if isBuiltIn,
           let canChangeBrightnessFn, canChangeBrightnessFn(displayID),
           let getBrightnessFn {
            var current: Float = 0.7
            if getBrightnessFn(displayID, &current) == 0 {
                return (.native, Double(min(max(current, 0.0), 1.0)))
            }
        }

        if ddcSupportCache[displayID] == true {
            return (.ddc, ddcBrightnessCache[displayID] ?? 0.75)
        }

        let sw = cachedSoftwareBrightness[displayID] ?? preference.softwareBrightness
        return (.software, min(max(sw, ColorTemperatureMath.minSoftwareBrightness), 1.0))
    }

    private func copyAllModes(for displayID: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: kCFBooleanTrue as Any] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] else {
            return []
        }
        return modes.filter { $0.isUsableForDesktopGUI() }
    }

    private func resolveNativePixels(modes: [DisplayModeDescriptor], fallbackMode: CGDisplayMode?, displayID: CGDirectDisplayID) -> (width: Int, height: Int) {
        let oneXModes = modes.filter { $0.pixelWidth == $0.logicalWidth && $0.pixelHeight == $0.logicalHeight }
        if let maxOneX = oneXModes.max(by: { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }) {
            return (maxOneX.pixelWidth, maxOneX.pixelHeight)
        }
        if let maxMode = modes.max(by: { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }) {
            return (maxMode.pixelWidth, maxMode.pixelHeight)
        }
        return (
            fallbackMode?.pixelWidth ?? CGDisplayPixelsWide(displayID),
            fallbackMode?.pixelHeight ?? CGDisplayPixelsHigh(displayID)
        )
    }

    private func buildRefreshOptions(modes: [CGDisplayMode], currentMode: CGDisplayMode?) -> [DisplayRefreshOption] {
        guard let currentMode else { return [] }
        let matching = modes.filter {
            $0.width == currentMode.width &&
            $0.height == currentMode.height &&
            $0.pixelWidth == currentMode.pixelWidth &&
            $0.pixelHeight == currentMode.pixelHeight &&
            $0.refreshRate > 0
        }
        var seen = Set<Int>()
        var options: [DisplayRefreshOption] = []
        for mode in matching.sorted(by: { $0.refreshRate > $1.refreshRate }) {
            let rounded = Int((mode.refreshRate * 10).rounded())
            guard seen.insert(rounded).inserted else { continue }
            let label = String(format: "%.0f Hz", mode.refreshRate.rounded())
            options.append(DisplayRefreshOption(refreshRate: mode.refreshRate, label: label))
        }
        return options
    }
}
