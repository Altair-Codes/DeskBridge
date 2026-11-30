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

    private let canChangeBrightnessFn: DisplayServicesCanChangeFn?
    private let getBrightnessFn: DisplayServicesGetBrightnessFn?
    private let setBrightnessFn: DisplayServicesSetBrightnessFn?

    private let onDisplaysChanged: @Sendable () -> Void
    private var reconfigDebounce: DispatchWorkItem?
    private var cachedSoftwareBrightness: [CGDirectDisplayID: Double] = [:]
    private var ddcSupportCache: [CGDirectDisplayID: Bool] = [:]
    private var ddcBrightnessCache: [CGDirectDisplayID: Double] = [:]
    private var ddcContrastCache: [CGDirectDisplayID: (supported: Bool, value: Double)] = [:]

    private static let reconfigCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
        guard let userInfo, !flags.contains(.beginConfigurationFlag) else { return }
        let manager = Unmanaged<DisplayManager>.fromOpaque(userInfo).takeUnretainedValue()
        manager.scheduleReconfigurationRefresh()
    }

    init(onDisplaysChanged: @escaping @Sendable () -> Void) {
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
            self?.ddcController.invalidateCache()
            self?.onDisplaysChanged()
        }
        reconfigDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    func collectDisplays(preferences: [String: DisplayPreference], probeDDC: Bool, onDDCProbed: @escaping @Sendable (CGDirectDisplayID) -> Void) -> [DisplayInfo] {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return [] }
        let onlineIDs = Array(ids.prefix(Int(count)))
        virtualHiDPIManager.cleanupDisconnected(onlineDisplayIDs: Set(onlineIDs))

        let virtualIDs = virtualHiDPIManager.managedVirtualDisplayIDs
        let physicalIDs = onlineIDs.filter { !virtualIDs.contains($0) && CGDisplayVendorNumber($0) != 0x4442 }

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
            let isBuiltIn = CGDisplayIsBuiltin(displayID) != 0
            let isMain = CGDisplayIsMain(displayID) != 0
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

            let nativeSize = resolveNativePixels(modes: descriptors, fallbackMode: currentCGMode, displayID: displayID)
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
                isBuiltIn: isBuiltIn
            )

            let activeVirtual = virtualHiDPIManager.activeInfo(for: displayID)
            let isPhysicallyMirrored = (CGDisplayIsInMirrorSet(displayID) != 0) && (activeVirtual == nil)
            let arrangementRole = DisplayRoleClassifier.classify(
                isMain: isMain,
                isPhysicallyMirrored: isPhysicallyMirrored,
                totalPhysicalDisplayCount: physicalIDs.count
            )
            let logicalWidth = activeVirtual?.logicalWidth ?? currentDescriptor.logicalWidth
            let logicalHeight = activeVirtual?.logicalHeight ?? currentDescriptor.logicalHeight
            let backingWidth = activeVirtual.map { $0.logicalWidth * 2 } ?? currentDescriptor.pixelWidth
            let backingHeight = activeVirtual.map { $0.logicalHeight * 2 } ?? currentDescriptor.pixelHeight
            let refreshRate = activeVirtual?.refreshRate ?? currentDescriptor.refreshRate
            let isCurrentlyHiDPI = activeVirtual != nil || currentDescriptor.isNativeHiDPI

            let refreshOptions = buildRefreshOptions(modes: allCGModes, currentMode: currentCGMode)
            let sizeMM = CGDisplayScreenSize(displayID)

            let (brightnessMode, brightnessValue) = resolveBrightnessState(
                displayID: displayID,
                isBuiltIn: isBuiltIn,
                preference: pref
            )
            let contrastState = ddcContrastCache[displayID] ?? (supported: false, value: 0.5)

            if probeDDC, !isBuiltIn, ddcSupportCache[displayID] == nil {
                probeDDCCapabilities(for: displayID, onDone: onDDCProbed)
            }

            let info = DisplayInfo(
                id: displayID,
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
                activeVirtualLogicalSize: activeVirtual.map { "\($0.logicalWidth) × \($0.logicalHeight)" },
                colorAdjustEnabled: pref.colorAdjustEnabled,
                colorTemperatureKelvin: pref.colorTemperatureKelvin,
                gammaAdjust: pref.gammaAdjust
            )
            displays.append(info)

            if brightnessMode == .software || pref.colorAdjustEnabled {
                let swBrightness = (brightnessMode == .software) ? brightnessValue : 1.0
                colorService.applySoftwareAdjustments(
                    displayID: displayID,
                    softwareBrightness: swBrightness,
                    colorAdjustEnabled: pref.colorAdjustEnabled,
                    kelvin: pref.colorTemperatureKelvin,
                    gamma: pref.gammaAdjust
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
        if let active = virtualHiDPIManager.activeInfo(for: displayID) {
            do {
                try virtualHiDPIManager.enable(
                    for: displayID,
                    name: "Display",
                    logicalWidth: active.logicalWidth,
                    logicalHeight: active.logicalHeight,
                    refreshRate: rate,
                    physicalSizeMM: CGDisplayScreenSize(displayID),
                    allowsVirtualDisplay: true
                )
                return true
            } catch {
                return false
            }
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
        switch preset.strategy {
        case .nativeMode:
            if virtualHiDPIManager.activeInfo(for: display.id) != nil {
                virtualHiDPIManager.disable(for: display.id)
            }
            let modes = copyAllModes(for: display.id)
            let matches = modes.filter {
                $0.width == preset.logicalWidth &&
                $0.height == preset.logicalHeight &&
                $0.pixelWidth > $0.width
            }
            guard let chosen = matches.min(by: { abs($0.refreshRate - display.refreshRate) < abs($1.refreshRate - display.refreshRate) }) else {
                throw VirtualHiDPIManager.VirtualHiDPIError.createFailed
            }
            let err = CGDisplaySetDisplayMode(display.id, chosen, nil)
            if err != .success {
                throw VirtualHiDPIManager.VirtualHiDPIError.mirrorFailed(err)
            }
        case .virtualMirror:
            try virtualHiDPIManager.enable(
                for: display.id,
                name: display.name,
                logicalWidth: preset.logicalWidth,
                logicalHeight: preset.logicalHeight,
                refreshRate: display.refreshRate,
                physicalSizeMM: display.physicalSizeMM,
                allowsVirtualDisplay: display.hiDPIEvaluation.needsVirtualDisplay
            )
        }
    }

    func disableVirtualHiDPI(for displayID: CGDirectDisplayID) {
        virtualHiDPIManager.disable(for: displayID)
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
        // 仅保留活跃状态，非核心探测结果可在窗口再次打开时轻量按需刷新
        ddcSupportCache = ddcSupportCache.filter { $0.value }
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
