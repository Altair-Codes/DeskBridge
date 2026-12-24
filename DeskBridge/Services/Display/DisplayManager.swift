import AppKit
import CoreGraphics
import Foundation
import IOKit
import IOKit.graphics

final class DisplayManager {
    private typealias DisplayServicesCanChangeFn = @convention(c) (CGDirectDisplayID) -> Bool
    private typealias DisplayServicesGetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias DisplayServicesSetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CoreDisplayInfoFn = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?

    private let ddcController = DDCController()
    private let colorService = DisplayColorService()
    private let overrideService = NativeHiDPIOverrideService()
    private var skyLight: SkyLightDisplayService { .shared }

    private let canChangeBrightnessFn: DisplayServicesCanChangeFn?
    private let getBrightnessFn: DisplayServicesGetBrightnessFn?
    private let setBrightnessFn: DisplayServicesSetBrightnessFn?
    private let coreDisplayInfoFn: CoreDisplayInfoFn?

    private let onDisplaysChanged: @Sendable (_ topologyChanged: Bool) -> Void
    private var reconfigDebounce: DispatchWorkItem?
    private var lastOnlineDisplayIDs: Set<CGDirectDisplayID> = []
    private var appliedColorSignature: [CGDirectDisplayID: String] = [:]
    private var suppressReconfigRefresh = false

    private var cachedSoftwareBrightness: [CGDirectDisplayID: Double] = [:]
    private var ddcSupportCache: [CGDirectDisplayID: Bool] = [:]
    private var ddcBrightnessCache: [CGDirectDisplayID: Double] = [:]
    private var ddcContrastCache: [CGDirectDisplayID: (supported: Bool, value: Double)] = [:]
    private var modeMetadataCache: [CGDirectDisplayID: [Int32: SkyLightDisplayService.MPModeMetadata]] = [:]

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
        if let coreDisplayHandle = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY),
           let sym = dlsym(coreDisplayHandle, "CoreDisplay_DisplayCreateInfoDictionary") {
            coreDisplayInfoFn = unsafeBitCast(sym, to: CoreDisplayInfoFn.self)
        } else {
            coreDisplayInfoFn = nil
        }
        CGDisplayRegisterReconfigurationCallback(Self.reconfigCallback, Unmanaged.passUnretained(self).toOpaque())

        // 仅检查上次软重连是否因断电/强退中断，绝不自动切换任何分辨率或缩放档位
        if SkyLightDisplayService.hasPendingReconnect {
            Task { [skyLight, onDisplaysChanged] in
                await skyLight.recoverStrandedDisplaysIfNeeded()
                onDisplaysChanged(true)
            }
        }
    }

    deinit {
        reconfigDebounce?.cancel()
        CGDisplayRemoveReconfigurationCallback(Self.reconfigCallback, Unmanaged.passUnretained(self).toOpaque())
    }

    private func scheduleReconfigurationRefresh() {
        guard !suppressReconfigRefresh else { return }
        reconfigDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let currentSet = Set(self.fetchOnlineDisplayIDs())
            let topologyChanged = (currentSet != self.lastOnlineDisplayIDs)
            if topologyChanged {
                self.ddcController.invalidateCache()
                self.ddcSupportCache = self.ddcSupportCache.filter { currentSet.contains($0.key) }
                self.appliedColorSignature = self.appliedColorSignature.filter { currentSet.contains($0.key) }
                self.modeMetadataCache = self.modeMetadataCache.filter { currentSet.contains($0.key) }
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
        includeModeOptions: Bool,
        onDDCProbed: @escaping @Sendable (CGDirectDisplayID) -> Void
    ) -> [DisplayInfo] {
        let physicalIDs = fetchOnlineDisplayIDs()
        lastOnlineDisplayIDs = Set(physicalIDs)

        let screenNamesByID = includeModeOptions ? Dictionary(
            uniqueKeysWithValues: NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, String)? in
                guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                    return nil
                }
                return (CGDirectDisplayID(number.uint32Value), screen.localizedName)
            }
        ) : [:]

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

            let allCGModes = includeModeOptions ? copyAllModes(for: displayID) : []
            let currentCGMode = CGDisplayCopyDisplayMode(displayID)
            let cgDescriptors = allCGModes.map {
                DisplayModeDescriptor(
                    logicalWidth: $0.width,
                    logicalHeight: $0.height,
                    pixelWidth: $0.pixelWidth,
                    pixelHeight: $0.pixelHeight,
                    refreshRate: $0.refreshRate
                )
            }

            let overrideStatus: DisplayOverrideStatus = includeModeOptions && !isBuiltIn
                ? overrideService.inspectStatus(vendorID: vendor, productID: model)
                : .notInstalled
            let overrideBackedSizes: [CustomLogicalResolution] = {
                if case let .installedValid(resolutions) = overrideStatus {
                    return resolutions
                }
                return []
            }()

            // 优先从 CoreDisplay / IOMobileFramebuffer 读取 EDID 真实硬件原生像素，防止 Override 8 字节 2× 缓冲被误判为面板物理像素
            let nativeSize = includeModeOptions ? resolveNativePixels(
                vendorID: vendor,
                productID: model,
                modes: cgDescriptors,
                overrideBackedLogicalSizes: overrideBackedSizes,
                fallbackMode: currentCGMode,
                displayID: displayID
            ) : (width: currentCGMode?.pixelWidth ?? CGDisplayPixelsWide(displayID),
                 height: currentCGMode?.pixelHeight ?? CGDisplayPixelsHigh(displayID))
            let validHzSet = extractValidPhysicalRefreshRatesHz(modes: allCGModes, nativeSize: nativeSize)
            let skyLightModes = includeModeOptions
                ? skyLight.usableModes(for: displayID, validRefreshRatesHz: isBuiltIn ? [] : validHzSet)
                : []

            if includeModeOptions, probeDDC || modeMetadataCache[displayID] == nil {
                modeMetadataCache[displayID] = skyLight.fetchModeMetadata(for: displayID)
            }
            let modeMeta = includeModeOptions ? (modeMetadataCache[displayID] ?? [:]) : [:]

            var mergedDescriptors = cgDescriptors
            mergedDescriptors.append(contentsOf: skyLightModes.map(\.descriptor))

            let activeSLMode = includeModeOptions
                ? (skyLight.currentMode(for: displayID)
                   ?? skyLight.activeSkyLightMode(for: displayID, ioDisplayModeID: currentCGMode?.ioDisplayModeID))
                : nil
            let currentIsVRR = activeSLMode.flatMap { modeMeta[$0.modeNumber]?.isVariableRefreshRate } ?? false
            let currentBitsPerSample = activeSLMode?.bitsPerSample ?? 8

            let currentLogicalW = currentCGMode?.width ?? activeSLMode?.logicalWidth ?? CGDisplayPixelsWide(displayID)
            let currentLogicalH = currentCGMode?.height ?? activeSLMode?.logicalHeight ?? CGDisplayPixelsHigh(displayID)
            let currentPixelW: Int = {
                if let cg = currentCGMode, cg.pixelWidth > cg.width { return cg.pixelWidth }
                if let sl = activeSLMode, sl.isHiDPI { return sl.pixelWidth }
                return currentCGMode?.pixelWidth ?? currentLogicalW
            }()
            let currentPixelH: Int = {
                if let cg = currentCGMode, cg.pixelHeight > cg.height { return cg.pixelHeight }
                if let sl = activeSLMode, sl.isHiDPI { return sl.pixelHeight }
                return currentCGMode?.pixelHeight ?? currentLogicalH
            }()
            let currentRate: Double = {
                if let cg = currentCGMode, cg.refreshRate > 0 { return cg.refreshRate }
                return activeSLMode?.refreshRate ?? 60.0
            }()

            let currentDescriptor = DisplayModeDescriptor(
                logicalWidth: currentLogicalW,
                logicalHeight: currentLogicalH,
                pixelWidth: currentPixelW,
                pixelHeight: currentPixelH,
                refreshRate: currentRate
            )

            let evaluation = HiDPICalculator.evaluate(
                nativePixelWidth: nativeSize.width,
                nativePixelHeight: nativeSize.height,
                currentMode: currentDescriptor,
                availableModes: mergedDescriptors,
                isBuiltIn: isBuiltIn,
                customResolutions: pref.customHiDPIResolutions
            )

            let isPhysicallyMirrored = CGDisplayIsInMirrorSet(displayID) != 0
            let arrangementRole = DisplayRoleClassifier.classify(
                isMain: isMain,
                isPhysicallyMirrored: isPhysicallyMirrored,
                totalPhysicalDisplayCount: physicalIDs.count
            )

            let refreshOptions = includeModeOptions ? buildRefreshOptions(
                cgModes: allCGModes,
                skyLightModes: skyLightModes,
                modeMeta: modeMeta,
                activeModeNumber: activeSLMode?.modeNumber,
                currentDescriptor: currentDescriptor
            ) : []
            let modeItems = includeModeOptions ? buildModeItems(
                skyLightModes: skyLightModes,
                cgModes: allCGModes,
                modeMeta: modeMeta,
                activeModeNumber: activeSLMode?.modeNumber,
                currentDescriptor: currentDescriptor
            ) : []
            let colorDepthOptions = includeModeOptions ? buildColorDepthOptions(
                skyLightModes: skyLightModes,
                currentDescriptor: currentDescriptor
            ) : []
            let rotationDegrees = includeModeOptions ? skyLight.currentRotationDegrees(for: displayID) : 0
            let underscanRatio = includeModeOptions && !isBuiltIn ? skyLight.getUnderscan(for: displayID) : nil
            let sizeMM = CGDisplayScreenSize(displayID)
            let canSoftReconnect = includeModeOptions && !isBuiltIn && skyLight.canSoftReconnect(displayID: displayID)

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
                logicalWidth: currentDescriptor.logicalWidth,
                logicalHeight: currentDescriptor.logicalHeight,
                backingPixelWidth: currentDescriptor.pixelWidth,
                backingPixelHeight: currentDescriptor.pixelHeight,
                refreshRate: currentDescriptor.refreshRate,
                currentIsVariableRefresh: currentIsVRR,
                physicalSizeMM: sizeMM,
                isCurrentlyHiDPI: currentDescriptor.isNativeHiDPI,
                canSoftReconnect: canSoftReconnect,
                brightnessMode: brightnessMode,
                brightness: brightnessValue,
                supportsDDCContrast: contrastState.supported,
                ddcContrast: contrastState.value,
                refreshOptions: refreshOptions,
                modeItems: modeItems,
                colorDepthOptions: colorDepthOptions,
                currentBitsPerSample: currentBitsPerSample,
                rotationDegrees: rotationDegrees,
                canRotate: includeModeOptions && !isBuiltIn && skyLight.canSetRotation,
                underscanRatio: underscanRatio,
                hiDPIEvaluation: evaluation,
                overrideStatus: overrideStatus,
                colorAdjustEnabled: pref.colorAdjustEnabled,
                colorTemperatureKelvin: pref.colorTemperatureKelvin,
                gammaAdjust: pref.gammaAdjust
            )
            displays.append(info)
        }

        return displays.sorted {
            if $0.isBuiltIn != $1.isBuiltIn { return !$0.isBuiltIn }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func setBrightness(_ value: Double, for display: DisplayInfo, preference: DisplayPreference, commit: Bool = true) -> DisplayPreference {
        let minAllowed = display.brightnessMode == .software ? ColorTemperatureMath.minSoftwareBrightness : 0.0
        let clamped = min(max(value, minAllowed), 1.0)
        var updated = preference
        switch display.brightnessMode {
        case .native:
            if let setBrightnessFn {
                _ = setBrightnessFn(display.id, Float(clamped))
            }
        case .combined:
            let decomposed = CombinedBrightnessMath.decompose(clamped)
            ddcBrightnessCache[display.id] = decomposed.hardwareRatio
            let ddcVal = UInt16((decomposed.hardwareRatio * 100.0).rounded())
            if commit {
                ddcController.writeVCPFinal(displayID: display.id, code: DDCController.vcpBrightness, value: ddcVal)
            } else {
                ddcController.writeVCPDebounced(displayID: display.id, code: DDCController.vcpBrightness, value: ddcVal)
            }

            let swBrightness = decomposed.softwareBrightness
            cachedSoftwareBrightness[display.id] = swBrightness
            updated.softwareBrightness = swBrightness
            applySoftwareBrightnessLUT(
                displayID: display.id,
                softwareBrightness: swBrightness,
                preference: updated
            )
        case .ddc:
            ddcBrightnessCache[display.id] = clamped
            let ddcVal = UInt16((clamped * 100.0).rounded())
            if commit {
                ddcController.writeVCPFinal(displayID: display.id, code: DDCController.vcpBrightness, value: ddcVal)
            } else {
                ddcController.writeVCPDebounced(displayID: display.id, code: DDCController.vcpBrightness, value: ddcVal)
            }
        case .software:
            cachedSoftwareBrightness[display.id] = clamped
            updated.softwareBrightness = clamped
            applySoftwareBrightnessLUT(
                displayID: display.id,
                softwareBrightness: clamped,
                preference: updated
            )
        }
        return updated
    }

    func setCombinedBrightnessEnabled(_ enabled: Bool, for display: DisplayInfo, preference: DisplayPreference) -> DisplayPreference {
        var updated = preference
        updated.combinedBrightnessEnabled = enabled
        updated.softwareBrightness = 1.0
        cachedSoftwareBrightness[display.id] = 1.0
        if !enabled {
            applySoftwareBrightnessLUT(
                displayID: display.id,
                softwareBrightness: 1.0,
                preference: updated
            )
        }
        return updated
    }

    private func applySoftwareBrightnessLUT(
        displayID: CGDirectDisplayID,
        softwareBrightness: Double,
        preference: DisplayPreference
    ) {
        let needsLUT = softwareBrightness < 0.995 || preference.colorAdjustEnabled
        let signature = makeColorSignature(
            needsSoftwareLUT: needsLUT,
            softwareBrightness: softwareBrightness,
            preference: preference
        )
        if needsLUT {
            guard appliedColorSignature[displayID] != signature else { return }
            appliedColorSignature[displayID] = signature
        } else {
            guard appliedColorSignature.removeValue(forKey: displayID) != nil else { return }
        }
        colorService.applySoftwareAdjustments(
            displayID: displayID,
            softwareBrightness: softwareBrightness,
            colorAdjustEnabled: preference.colorAdjustEnabled,
            kelvin: preference.colorTemperatureKelvin,
            gamma: preference.gammaAdjust
        )
    }

    private func effectiveSoftwareBrightness(mode: BrightnessControlMode, displayBrightness: Double) -> Double {
        switch mode {
        case .native, .ddc:
            return 1.0
        case .combined:
            return CombinedBrightnessMath.decompose(displayBrightness).softwareBrightness
        case .software:
            return min(max(displayBrightness, ColorTemperatureMath.minSoftwareBrightness), 1.0)
        }
    }

    func setDDCContrast(_ value: Double, for displayID: CGDirectDisplayID, commit: Bool = true) {
        let clamped = min(max(value, 0.0), 1.0)
        ddcContrastCache[displayID] = (true, clamped)
        let ddcVal = UInt16((clamped * 100.0).rounded())
        if commit {
            ddcController.writeVCPFinal(displayID: displayID, code: DDCController.vcpContrast, value: ddcVal)
        } else {
            ddcController.writeVCPDebounced(displayID: displayID, code: DDCController.vcpContrast, value: ddcVal)
        }
    }

    func setDDCValue(code: UInt8, normalizedValue: Double, for displayID: CGDirectDisplayID, commit: Bool = true) {
        let clamped = min(max(normalizedValue, 0.0), 1.0)
        let ddcVal = UInt16((clamped * 100.0).rounded())
        if commit {
            ddcController.writeVCPFinal(displayID: displayID, code: code, value: ddcVal)
        } else {
            ddcController.writeVCPDebounced(displayID: displayID, code: code, value: ddcVal)
        }
    }

    func readDDCAdvancedState(for displayID: CGDirectDisplayID, completion: @escaping @Sendable (DDCAdvancedState) -> Void) {
        let codes: [UInt8] = [
            DDCController.vcpRedGain,
            DDCController.vcpGreenGain,
            DDCController.vcpBlueGain,
            DDCController.vcpRedBlackLevel,
            DDCController.vcpGreenBlackLevel,
            DDCController.vcpBlueBlackLevel,
            DDCController.vcpInputSource
        ]
        ddcController.readMultiVCP(displayID: displayID, codes: codes) { result in
            func ratio(_ code: UInt8, fallback: Double) -> Double {
                guard let pair = result[code], pair.max > 0 else { return fallback }
                return min(max(Double(pair.current) / Double(pair.max), 0.0), 1.0)
            }
            let state = DDCAdvancedState(
                isLoaded: true,
                redGain: ratio(DDCController.vcpRedGain, fallback: 0.5),
                greenGain: ratio(DDCController.vcpGreenGain, fallback: 0.5),
                blueGain: ratio(DDCController.vcpBlueGain, fallback: 0.5),
                redBlackLevel: ratio(DDCController.vcpRedBlackLevel, fallback: 0.5),
                greenBlackLevel: ratio(DDCController.vcpGreenBlackLevel, fallback: 0.5),
                blueBlackLevel: ratio(DDCController.vcpBlueBlackLevel, fallback: 0.5),
                currentInputSource: result[DDCController.vcpInputSource]?.current
            )
            completion(state)
        }
    }

    func selectDDCInputSource(_ value: UInt16, for displayID: CGDirectDisplayID, completion: (@Sendable (Bool) -> Void)? = nil) {
        ddcController.writeVCPImmediate(displayID: displayID, code: DDCController.vcpInputSource, value: value, completion: completion)
    }

    func setDDCPowerMode(_ value: UInt16, for displayID: CGDirectDisplayID, completion: (@Sendable (Bool) -> Void)? = nil) {
        ddcController.writeVCPImmediate(displayID: displayID, code: DDCController.vcpPowerMode, value: value, completion: completion)
    }

    func performDDCFactoryReset(for displayID: CGDirectDisplayID, completion: (@Sendable (Bool) -> Void)? = nil) {
        ddcController.writeVCPImmediate(displayID: displayID, code: DDCController.vcpFactoryReset, value: 1, completion: completion)
    }

    func applyResolvedColorOutput(_ output: EffectiveColorOutput, for display: DisplayInfo, animated: Bool = false) {
        colorService.applyAppICCProfileIfNeeded(targetPath: output.preferredICCPath, for: display.id)

        let lutSignature = [
            String(format: "%.3f", output.softwareBrightness),
            String(format: "%.3f", output.contrast),
            String(format: "%.3f", output.gain),
            String(format: "%.3f", output.gamma),
            String(format: "%.3f-%.3f-%.3f", output.gammaRGB.red, output.gammaRGB.green, output.gammaRGB.blue),
            String(format: "%.3f-%.3f-%.3f", output.gainRGB.red, output.gainRGB.green, output.gainRGB.blue),
            String(format: "%.0f", output.kelvin),
            String(format: "%.3f-%.3f-%.3f", output.ambientTrueToneGain.red, output.ambientTrueToneGain.green, output.ambientTrueToneGain.blue)
        ].joined(separator: "|")

        let lut = output.buildLUT(entries: 256)
        if !lut.isIdentity {
            guard appliedColorSignature[display.id] != lutSignature else { return }
            appliedColorSignature[display.id] = lutSignature
        } else {
            guard appliedColorSignature.removeValue(forKey: display.id) != nil else { return }
        }
        colorService.applyEffectiveColorOutput(output, to: display.id, transitionDuration: animated ? 2.8 : 0)
    }

    func setRefreshOption(_ option: DisplayRefreshOption, for display: DisplayInfo) -> Bool {
        if let modeNumber = option.modeNumber {
            return skyLight.switchToExactMode(displayID: display.id, modeNumber: modeNumber)
        }
        return setRefreshRate(option.refreshRate, for: display)
    }

    func applyDisplayModeItem(_ item: DisplayModeItem, for display: DisplayInfo) async -> HiDPIActivationOutcome {
        let previousSnapshot = captureSnapshot(for: display.id)
        if let modeNumber = item.modeNumber, skyLight.applyRawMode(displayID: display.id, modeNumber: modeNumber) {
            try? await Task.sleep(nanoseconds: 180_000_000)
            if let actual = readActualCurrentMode(for: display.id),
               actual.logicalWidth == item.logicalWidth && actual.logicalHeight == item.logicalHeight {
                return HiDPIActivationOutcome(
                    displayID: display.id,
                    displayName: display.name,
                    message: "已切换至 \(item.logicalWidth) × \(item.logicalHeight)（\(item.refreshTag) · \(item.bitsPerSample)bit）。",
                    requiresUserConfirmation: true,
                    appliedDescriptor: actual,
                    previousSnapshot: previousSnapshot
                )
            }
        }

        if await switchDisplayModeVerified(
            displayID: display.id,
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight,
            logicalWidth: item.logicalWidth,
            logicalHeight: item.logicalHeight,
            hiDPI: item.isHiDPI,
            preferredRefreshRate: item.refreshRate
        ) {
            return HiDPIActivationOutcome(
                displayID: display.id,
                displayName: display.name,
                message: "已切换至 \(item.logicalWidth) × \(item.logicalHeight)。",
                requiresUserConfirmation: true,
                appliedDescriptor: readActualCurrentMode(for: display.id),
                previousSnapshot: previousSnapshot
            )
        }

        if let previousSnapshot {
            _ = await restoreSnapshot(previousSnapshot, for: display.id)
        }
        return HiDPIActivationOutcome(
            displayID: display.id,
            displayName: display.name,
            message: "切换显示模式 \(item.logicalWidth) × \(item.logicalHeight) 未通过校验，已保留原显示设置。",
            requiresUserConfirmation: false,
            appliedDescriptor: readActualCurrentMode(for: display.id),
            previousSnapshot: nil
        )
    }

    func setColorDepth(bitsPerSample: Int, for displayID: CGDirectDisplayID) -> Bool {
        skyLight.switchColorDepth(displayID: displayID, bitsPerSample: bitsPerSample)
    }

    func setRotation(degrees: Int, for displayID: CGDirectDisplayID) -> Bool {
        skyLight.setRotation(displayID: displayID, degrees: degrees)
    }

    func setUnderscan(_ ratio: Double, for displayID: CGDirectDisplayID) -> Bool {
        skyLight.setUnderscan(displayID: displayID, ratio: ratio)
    }

    func setRefreshRate(_ rate: Double, for display: DisplayInfo) -> Bool {
        return switchDisplayMode(
            displayID: display.id,
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight,
            logicalWidth: display.logicalWidth,
            logicalHeight: display.logicalHeight,
            hiDPI: display.isCurrentlyHiDPI,
            preferredRefreshRate: rate
        )
    }

    /// 保持用户当前原有分辨率（如 2560×1440）完全不变，原地开启系统原生 2× HiDPI：
    /// 1. 若当前 WindowServer / SkyLight 模式表已具备该原分辨率 2× 档位，0.2 秒直接切入（免密码、免闪烁）；
    /// 2. 否则写入系统成对 Override 配置 -> 若双屏在线自动软重连重载 -> 自动切入原分辨率 2× HiDPI。
    func enableInPlaceNativeHiDPI(for display: DisplayInfo) async throws -> HiDPIActivationOutcome {
        let targetW = display.inPlaceTargetWidth
        let targetH = display.inPlaceTargetHeight
        let previousSnapshot = captureSnapshot(for: display.id)

        // 路径 1：系统或 SkyLight 隐藏表已具备该分辨率 2× HiDPI，直接无损切入并做 180ms 回读校验
        if await switchDisplayModeVerified(
            displayID: display.id,
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight,
            logicalWidth: targetW,
            logicalHeight: targetH,
            hiDPI: true,
            preferredRefreshRate: display.refreshRate
        ) {
            let actual = readActualCurrentMode(for: display.id)
            return HiDPIActivationOutcome(
                displayID: display.id,
                displayName: display.name,
                message: "已在保持 \(targetW) × \(targetH) 原分辨率不变的情况下开启系统原生 HiDPI。",
                requiresUserConfirmation: true,
                appliedDescriptor: actual,
                previousSnapshot: previousSnapshot
            )
        }

        // 若路径 1 未生效且意外偏移，优先确保回到安全状态
        if let postPath1 = readActualCurrentMode(for: display.id),
           let previousSnapshot,
           (postPath1.logicalWidth != previousSnapshot.logicalWidth
            || postPath1.logicalHeight != previousSnapshot.logicalHeight
            || postPath1.isNativeHiDPI != previousSnapshot.isHiDPI) {
            _ = await restoreSnapshot(previousSnapshot, for: display.id)
        }

        // 路径 2：需先安装、升级旧版，或将旧版多档臃肿配置刷新为当前精简版成对 Override Plist
        var resolutions = display.hiDPIEvaluation.recommendedOverrideResolutions
        let targetItem = CustomLogicalResolution(width: (targetW / 2) * 2, height: (targetH / 2) * 2)
        if !resolutions.contains(targetItem) {
            resolutions.insert(targetItem, at: 0)
        }

        let needsInstallOrRefreshOverride: Bool = {
            switch display.overrideStatus {
            case .notInstalled, .needsUpgrade:
                return true
            case let .installedValid(existing):
                return !existing.contains(targetItem) || Set(existing) != Set(resolutions)
            }
        }()

        if needsInstallOrRefreshOverride {
            try await overrideService.installOverride(
                vendorID: display.vendorID,
                productID: display.modelID,
                productName: display.name,
                nativeWidth: display.nativePixelWidth,
                nativeHeight: display.nativePixelHeight,
                logicalResolutions: resolutions
            )
        }

        // 路径 2A：存在内屏或第二块屏幕在线，直接通过 SkyLight 软重连当场加载并切入原分辨率 2× HiDPI
        if skyLight.canSoftReconnect(displayID: display.id) {
            return try await activateAfterSoftReconnect(
                for: display,
                targetLogicalWidth: targetW,
                targetLogicalHeight: targetH,
                previousSnapshot: previousSnapshot,
                contextPrefix: "已自动重载显示配置"
            )
        }

        // 路径 2B：单屏连接（如单屏 Mac mini / 合盖模式），不自动断屏，提示重插一次视频线后点击开启
        return HiDPIActivationOutcome(
            displayID: display.id,
            displayName: display.name,
            message: "系统原生 HiDPI 配置已就绪。因当前仅连接这一台屏幕，为避免黑屏未执行软件断连——请重插一次显示器视频线（或注销重登），再点一次按钮即可在 \(targetW) × \(targetH) 原分辨率下开启 HiDPI。",
            requiresUserConfirmation: false,
            appliedDescriptor: readActualCurrentMode(for: display.id),
            previousSnapshot: nil
        )
    }

    /// 对已写入 Override 但尚未重载的外接屏单独执行一次安全软重连并切入原分辨率 HiDPI（失败自动回滚防缩小）
    func softReconnectAndActivateInPlaceHiDPI(for display: DisplayInfo) async throws -> HiDPIActivationOutcome {
        let targetW = display.inPlaceTargetWidth
        let targetH = display.inPlaceTargetHeight
        let previousSnapshot = captureSnapshot(for: display.id)
        return try await activateAfterSoftReconnect(
            for: display,
            targetLogicalWidth: targetW,
            targetLogicalHeight: targetH,
            previousSnapshot: previousSnapshot,
            contextPrefix: "软重连完成"
        )
    }

    func applyHiDPIPreset(_ preset: HiDPIPreset, for display: DisplayInfo) async -> HiDPIActivationOutcome {
        let previousSnapshot = captureSnapshot(for: display.id)
        if await switchDisplayModeVerified(
            displayID: display.id,
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight,
            logicalWidth: preset.logicalWidth,
            logicalHeight: preset.logicalHeight,
            hiDPI: true,
            preferredRefreshRate: display.refreshRate
        ) {
            return HiDPIActivationOutcome(
                displayID: display.id,
                displayName: display.name,
                message: "已切换至 \(preset.logicalWidth) × \(preset.logicalHeight) 原生 HiDPI（渲染缓冲 \(preset.backingWidth) × \(preset.backingHeight)）。",
                requiresUserConfirmation: true,
                appliedDescriptor: readActualCurrentMode(for: display.id),
                previousSnapshot: previousSnapshot
            )
        }

        if let previousSnapshot {
            _ = await restoreSnapshot(previousSnapshot, for: display.id)
        }
        return HiDPIActivationOutcome(
            displayID: display.id,
            displayName: display.name,
            message: "无法切换到 \(preset.logicalWidth) × \(preset.logicalHeight) HiDPI，已自动保留原显示模式。",
            requiresUserConfirmation: false,
            appliedDescriptor: readActualCurrentMode(for: display.id),
            previousSnapshot: nil
        )
    }

    /// 当外接屏意外落入 2× 后端对应的超大 1× LoDPI（如 2K 屏变成 5120×2880@1×）时，一键恢复物理原生 1× 分辨率
    func recoverFromOversizedLoDPI(for display: DisplayInfo) async -> HiDPIActivationOutcome {
        if await switchDisplayModeVerified(
            displayID: display.id,
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight,
            logicalWidth: display.nativePixelWidth,
            logicalHeight: display.nativePixelHeight,
            hiDPI: false,
            preferredRefreshRate: display.refreshRate
        ) {
            return HiDPIActivationOutcome(
                displayID: display.id,
                displayName: display.name,
                message: "已将桌面从超大 1× 缩放恢复为面板原生 \(display.nativePixelWidth) × \(display.nativePixelHeight)。",
                requiresUserConfirmation: false,
                appliedDescriptor: readActualCurrentMode(for: display.id),
                previousSnapshot: nil
            )
        }
        return HiDPIActivationOutcome(
            displayID: display.id,
            displayName: display.name,
            message: "恢复原生分辨率未能通过自动校验，请在系统显示器设置中确认 \(display.nativePixelWidth) × \(display.nativePixelHeight)。",
            requiresUserConfirmation: false,
            appliedDescriptor: readActualCurrentMode(for: display.id),
            previousSnapshot: nil
        )
    }

    func restoreSnapshot(_ snapshot: DisplayModeSnapshot, for displayID: CGDirectDisplayID) async -> Bool {
        let fallbackNativeW = max(snapshot.logicalWidth, snapshot.pixelWidth / (snapshot.isHiDPI ? 2 : 1))
        let fallbackNativeH = max(snapshot.logicalHeight, snapshot.pixelHeight / (snapshot.isHiDPI ? 2 : 1))

        if await switchDisplayModeVerified(
            displayID: displayID,
            nativeWidth: fallbackNativeW,
            nativeHeight: fallbackNativeH,
            logicalWidth: snapshot.logicalWidth,
            logicalHeight: snapshot.logicalHeight,
            hiDPI: snapshot.isHiDPI,
            preferredRefreshRate: snapshot.refreshRate
        ) {
            return true
        }

        if let rawMode = snapshot.skyLightModeNumber,
           skyLight.applyRawMode(displayID: displayID, modeNumber: rawMode) {
            try? await Task.sleep(nanoseconds: 180_000_000)
            if let actual = readActualCurrentMode(for: displayID),
               ModeSwitchVerification.matches(
                   actual: actual,
                   expectedLogicalWidth: snapshot.logicalWidth,
                   expectedLogicalHeight: snapshot.logicalHeight,
                   requireHiDPI: snapshot.isHiDPI
               ) {
                return true
            }
        }
        return false
    }

    /// 关闭 HiDPI 切回原始 LoDPI（若当前就是原分辨率 2560×1440 HiDPI，则原地切回 2560×1440 1× LoDPI，桌面大小不变）
    func restoreNativeLoDPI(for display: DisplayInfo) -> Bool {
        let targetW = (display.nativePixelWidth < 3840 && display.logicalWidth == display.nativePixelWidth)
            ? display.logicalWidth
            : display.nativePixelWidth
        let targetH = (display.nativePixelWidth < 3840 && display.logicalHeight == display.nativePixelHeight)
            ? display.logicalHeight
            : display.nativePixelHeight
        return switchDisplayMode(
            displayID: display.id,
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight,
            logicalWidth: targetW,
            logicalHeight: targetH,
            hiDPI: false,
            preferredRefreshRate: display.refreshRate
        )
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
        _ = restoreNativeLoDPI(for: display)
        try await overrideService.uninstallOverride(vendorID: display.vendorID, productID: display.modelID)
    }

    func loadColorProfiles(for displayID: CGDirectDisplayID) -> [ColorProfileOption] {
        colorService.availableProfiles(for: displayID)
    }

    @discardableResult
    func selectColorProfile(_ profile: ColorProfileOption, for displayID: CGDirectDisplayID) -> Bool {
        let ok = colorService.setProfile(url: profile.url, for: displayID)
        if ok {
            appliedColorSignature.removeValue(forKey: displayID)
        }
        return ok
    }

    func applyColorAdjustment(for display: DisplayInfo, preference: DisplayPreference) {
        let swBrightness = effectiveSoftwareBrightness(mode: display.brightnessMode, displayBrightness: display.brightness)
        let needsLUT = swBrightness < 0.995 || preference.colorAdjustEnabled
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
        let swBrightness = effectiveSoftwareBrightness(mode: display.brightnessMode, displayBrightness: display.brightness)
        colorService.applySoftwareAdjustments(
            displayID: display.id,
            softwareBrightness: swBrightness,
            colorAdjustEnabled: false,
            kelvin: ColorTemperatureMath.neutralKelvin,
            gamma: 1.0
        )
    }

    func releaseNonEssentialCaches() {
        modeMetadataCache.removeAll()
        ddcController.cancelPendingWrites()
    }

    func shutdownCleanup() {
        colorService.restoreAllColorAdjustments()
    }

    // MARK: - Private Mode & Hardware Helpers

    private func activateAfterSoftReconnect(
        for display: DisplayInfo,
        targetLogicalWidth: Int,
        targetLogicalHeight: Int,
        previousSnapshot: DisplayModeSnapshot?,
        contextPrefix: String
    ) async throws -> HiDPIActivationOutcome {
        suppressReconfigRefresh = true
        defer {
            suppressReconfigRefresh = false
            scheduleReconfigurationRefresh()
        }

        let restoredID = try await skyLight.softReconnect(displayID: display.id)
        let refreshedModes = copyAllModes(for: restoredID)
        let validHzSet = extractValidPhysicalRefreshRatesHz(
            modes: refreshedModes,
            nativeSize: (width: display.nativePixelWidth, height: display.nativePixelHeight)
        )
        _ = await skyLight.waitForHiDPIMode(
            displayID: restoredID,
            logicalWidth: targetLogicalWidth,
            logicalHeight: targetLogicalHeight,
            validRefreshRatesHz: validHzSet
        )

        if await switchDisplayModeVerified(
            displayID: restoredID,
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight,
            logicalWidth: targetLogicalWidth,
            logicalHeight: targetLogicalHeight,
            hiDPI: true,
            preferredRefreshRate: display.refreshRate
        ) {
            let actual = readActualCurrentMode(for: restoredID)
            let rateSuffix = actual.map { $0.refreshRate > 0 ? String(format: " @ %.0fHz", $0.refreshRate.rounded()) : "" } ?? ""
            return HiDPIActivationOutcome(
                displayID: restoredID,
                displayName: display.name,
                message: "\(contextPrefix)，已在保持 \(targetLogicalWidth) × \(targetLogicalHeight)\(rateSuffix) 原分辨率不变的情况下开启原生 HiDPI。",
                requiresUserConfirmation: true,
                appliedDescriptor: actual,
                previousSnapshot: previousSnapshot
            )
        }

        // 切换未通过校验：强制回滚到先前模式或安全原生 1× 分辨率，绝不让显示器留在 5120×2880@1× 等超大缩小界面
        var rolledBack = false
        if let previousSnapshot {
            rolledBack = await restoreSnapshot(previousSnapshot, for: restoredID)
        }
        if !rolledBack || (readActualCurrentMode(for: restoredID).map {
            ModeSwitchVerification.isOversizedLoDPI(
                actualLogicalWidth: $0.logicalWidth,
                actualLogicalHeight: $0.logicalHeight,
                nativePixelWidth: display.nativePixelWidth,
                nativePixelHeight: display.nativePixelHeight,
                isHiDPI: $0.isNativeHiDPI
            )
        } ?? false) {
            _ = await switchDisplayModeVerified(
                displayID: restoredID,
                nativeWidth: display.nativePixelWidth,
                nativeHeight: display.nativePixelHeight,
                logicalWidth: display.nativePixelWidth,
                logicalHeight: display.nativePixelHeight,
                hiDPI: false,
                preferredRefreshRate: display.refreshRate
            )
        }

        return HiDPIActivationOutcome(
            displayID: restoredID,
            displayName: display.name,
            message: "原生 HiDPI 配置已加载，但当前线缆或芯片带宽未开放 \(targetLogicalWidth * 2) × \(targetLogicalHeight * 2) HiDPI 模式，已自动回退到 \(display.nativePixelWidth) × \(display.nativePixelHeight) 防止画面缩小。",
            requiresUserConfirmation: false,
            appliedDescriptor: readActualCurrentMode(for: restoredID),
            previousSnapshot: nil
        )
    }

    func captureSnapshot(for displayID: CGDirectDisplayID) -> DisplayModeSnapshot? {
        let cgMode = CGDisplayCopyDisplayMode(displayID)
        let slMode = skyLight.currentMode(for: displayID)
        guard cgMode != nil || slMode != nil else { return nil }

        let logicalW = cgMode?.width ?? slMode?.logicalWidth ?? CGDisplayPixelsWide(displayID)
        let logicalH = cgMode?.height ?? slMode?.logicalHeight ?? CGDisplayPixelsHigh(displayID)
        let isHiDPI = (cgMode.map { $0.pixelWidth > $0.width } ?? false) || (slMode?.isHiDPI ?? false)
        let pixelW: Int = {
            if let cgMode, cgMode.pixelWidth > cgMode.width { return cgMode.pixelWidth }
            if let slMode, slMode.isHiDPI { return slMode.pixelWidth }
            return cgMode?.pixelWidth ?? logicalW
        }()
        let pixelH: Int = {
            if let cgMode, cgMode.pixelHeight > cgMode.height { return cgMode.pixelHeight }
            if let slMode, slMode.isHiDPI { return slMode.pixelHeight }
            return cgMode?.pixelHeight ?? logicalH
        }()
        let rate: Double = {
            if let cgMode, cgMode.refreshRate > 0 { return cgMode.refreshRate }
            return slMode?.refreshRate ?? 60.0
        }()

        return DisplayModeSnapshot(
            displayID: displayID,
            logicalWidth: logicalW,
            logicalHeight: logicalH,
            pixelWidth: pixelW,
            pixelHeight: pixelH,
            refreshRate: rate,
            isHiDPI: isHiDPI,
            skyLightModeNumber: slMode?.modeNumber
        )
    }

    private func readActualCurrentMode(for displayID: CGDirectDisplayID) -> DisplayModeDescriptor? {
        guard let snapshot = captureSnapshot(for: displayID) else { return nil }
        return DisplayModeDescriptor(
            logicalWidth: snapshot.logicalWidth,
            logicalHeight: snapshot.logicalHeight,
            pixelWidth: snapshot.pixelWidth,
            pixelHeight: snapshot.pixelHeight,
            refreshRate: snapshot.refreshRate
        )
    }

    private func switchDisplayModeVerified(
        displayID: CGDirectDisplayID,
        nativeWidth: Int,
        nativeHeight: Int,
        logicalWidth: Int,
        logicalHeight: Int,
        hiDPI: Bool,
        preferredRefreshRate: Double
    ) async -> Bool {
        let cgModes = copyAllModes(for: displayID)
        let cgCandidates = cgModes.map { mode in
            DisplayModeCandidate(
                modeNumber: mode.ioDisplayModeID,
                logicalWidth: mode.width,
                logicalHeight: mode.height,
                pixelWidth: mode.pixelWidth,
                pixelHeight: mode.pixelHeight,
                refreshRate: mode.refreshRate,
                scale: mode.pixelWidth > mode.width ? 2.0 : 1.0,
                depth: 8,
                flags: 0
            )
        }
        let validHzSet = extractValidPhysicalRefreshRatesHz(
            modes: cgModes,
            nativeSize: (width: nativeWidth, height: nativeHeight)
        )
        let rankedCG = hiDPI
            ? DisplayModeSelector.rankedHiDPICandidates(
                modes: cgCandidates,
                targetLogicalWidth: logicalWidth,
                targetLogicalHeight: logicalHeight,
                preferredRefreshRate: preferredRefreshRate,
                preferredDepth: 8,
                validRefreshRatesHz: validHzSet
            )
            : DisplayModeSelector.rankedLoDPICandidates(
                modes: cgCandidates,
                targetLogicalWidth: logicalWidth,
                targetLogicalHeight: logicalHeight,
                preferredRefreshRate: preferredRefreshRate,
                preferredDepth: 8,
                validRefreshRatesHz: validHzSet
            )

        for candidate in rankedCG {
            guard let cgMode = cgModes.first(where: {
                $0.ioDisplayModeID == candidate.modeNumber &&
                $0.width == candidate.logicalWidth &&
                $0.height == candidate.logicalHeight
            }) else { continue }

            var applied = false
            var config: CGDisplayConfigRef?
            if CGBeginDisplayConfiguration(&config) == .success, let cfg = config {
                CGConfigureDisplayWithDisplayMode(cfg, displayID, cgMode, nil)
                applied = (CGCompleteDisplayConfiguration(cfg, .permanently) == .success)
            }
            if !applied {
                applied = (CGDisplaySetDisplayMode(displayID, cgMode, nil) == .success)
            }
            if applied {
                try? await Task.sleep(nanoseconds: 180_000_000)
                if let actual = readActualCurrentMode(for: displayID),
                   ModeSwitchVerification.matches(
                       actual: actual,
                       expectedLogicalWidth: logicalWidth,
                       expectedLogicalHeight: logicalHeight,
                       requireHiDPI: hiDPI
                   ) {
                    return true
                }
            }
        }

        // 公开 CoreGraphics 隐藏了该模式（最典型：1K/2K 屏原分辨率 @ 2×），通过 SkyLight 按色深与刷新率降档依次尝试并回读校验
        let skyLightCandidates = skyLight.usableModes(for: displayID, validRefreshRatesHz: validHzSet).map(\.candidate)
        let preferredDepth = skyLight.currentMode(for: displayID)?.depth
        let rankedSL = hiDPI
            ? DisplayModeSelector.rankedHiDPICandidates(
                modes: skyLightCandidates,
                targetLogicalWidth: logicalWidth,
                targetLogicalHeight: logicalHeight,
                preferredRefreshRate: preferredRefreshRate,
                preferredDepth: preferredDepth,
                validRefreshRatesHz: validHzSet
            )
            : DisplayModeSelector.rankedLoDPICandidates(
                modes: skyLightCandidates,
                targetLogicalWidth: logicalWidth,
                targetLogicalHeight: logicalHeight,
                preferredRefreshRate: preferredRefreshRate,
                preferredDepth: preferredDepth,
                validRefreshRatesHz: validHzSet
            )

        for candidate in rankedSL {
            guard skyLight.applyRawMode(displayID: displayID, modeNumber: candidate.modeNumber) else { continue }
            try? await Task.sleep(nanoseconds: 180_000_000)
            if let actual = readActualCurrentMode(for: displayID),
               ModeSwitchVerification.matches(
                   actual: actual,
                   expectedLogicalWidth: logicalWidth,
                   expectedLogicalHeight: logicalHeight,
                   requireHiDPI: hiDPI
               ) {
                return true
            }
        }

        return false
    }

    private func switchDisplayMode(
        displayID: CGDirectDisplayID,
        nativeWidth: Int,
        nativeHeight: Int,
        logicalWidth: Int,
        logicalHeight: Int,
        hiDPI: Bool,
        preferredRefreshRate: Double
    ) -> Bool {
        let cgModes = copyAllModes(for: displayID)
        let cgMatches = cgModes.filter { mode in
            guard mode.width == logicalWidth && mode.height == logicalHeight else { return false }
            if hiDPI {
                return mode.pixelWidth > mode.width && mode.pixelHeight > mode.height
            } else {
                return mode.pixelWidth == mode.width && mode.pixelHeight == mode.height
            }
        }

        if let bestCG = cgMatches.min(by: { lhs, rhs in
            let d0 = abs(lhs.refreshRate - preferredRefreshRate)
            let d1 = abs(rhs.refreshRate - preferredRefreshRate)
            if abs(d0 - d1) <= 0.6 { return lhs.refreshRate > rhs.refreshRate }
            return d0 < d1
        }) {
            var config: CGDisplayConfigRef?
            if CGBeginDisplayConfiguration(&config) == .success, let cfg = config {
                CGConfigureDisplayWithDisplayMode(cfg, displayID, bestCG, nil)
                if CGCompleteDisplayConfiguration(cfg, .permanently) == .success {
                    return true
                }
            }
            if CGDisplaySetDisplayMode(displayID, bestCG, nil) == .success {
                return true
            }
        }

        // 公开 CoreGraphics 隐藏了该模式（最典型：2560×1440 屏上的 2560×1440 @ 2x），走 SkyLight 直切
        let validHzSet = extractValidPhysicalRefreshRatesHz(
            modes: cgModes,
            nativeSize: (width: nativeWidth, height: nativeHeight)
        )
        return skyLight.switchToMode(
            displayID: displayID,
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            hiDPI: hiDPI,
            preferredRefreshRate: preferredRefreshRate,
            validRefreshRatesHz: validHzSet
        )
    }

    private func makeColorSignature(
        needsSoftwareLUT: Bool,
        softwareBrightness: Double,
        preference: DisplayPreference
    ) -> String {
        "\(needsSoftwareLUT)-\(String(format: "%.3f", softwareBrightness))-\(preference.colorAdjustEnabled)-\(Int(preference.colorTemperatureKelvin))-\(String(format: "%.2f", preference.gammaAdjust))"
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
            let hw = ddcBrightnessCache[displayID] ?? 0.75
            if preference.combinedBrightnessEnabled {
                let sw: Double
                if hw <= 0.005 {
                    sw = cachedSoftwareBrightness[displayID] ?? min(max(preference.softwareBrightness, CombinedBrightnessMath.minSoftwareBrightness), 1.0)
                } else {
                    sw = 1.0
                }
                return (.combined, CombinedBrightnessMath.combine(hardwareRatio: hw, softwareBrightness: sw))
            }
            return (.ddc, hw)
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

    /// 优先通过 `CoreDisplay_DisplayCreateInfoDictionary(displayID)` 与 Apple Silicon `IOMobileFramebuffer`/`AppleCLCD2`
    /// 读取硬件 EDID 原生像素；回退推导时显式排除已注入的 Override 2× 缓冲，防止 2K 屏被误判为 5K 物理屏。
    private func resolveNativePixels(
        vendorID: UInt32,
        productID: UInt32,
        modes: [DisplayModeDescriptor],
        overrideBackedLogicalSizes: [CustomLogicalResolution],
        fallbackMode: CGDisplayMode?,
        displayID: CGDirectDisplayID
    ) -> (width: Int, height: Int) {
        if let coreDisplayNative = queryHardwareNativePixelsFromCoreDisplay(displayID: displayID) {
            return coreDisplayNative
        }
        if let hw = queryHardwareNativePixelsFromIORegistry(vendorID: vendorID, productID: productID) {
            return hw
        }

        let fallbackDescriptor: DisplayModeDescriptor? = {
            if let fallbackMode {
                return DisplayModeDescriptor(
                    logicalWidth: fallbackMode.width,
                    logicalHeight: fallbackMode.height,
                    pixelWidth: fallbackMode.pixelWidth,
                    pixelHeight: fallbackMode.pixelHeight,
                    refreshRate: fallbackMode.refreshRate
                )
            }
            let w = CGDisplayPixelsWide(displayID)
            let h = CGDisplayPixelsHigh(displayID)
            guard w > 0, h > 0 else { return nil }
            return DisplayModeDescriptor(
                logicalWidth: w,
                logicalHeight: h,
                pixelWidth: w,
                pixelHeight: h,
                refreshRate: 60.0
            )
        }()

        return HiDPICalculator.resolveNativePixelsFallback(
            modes: modes,
            overrideBackedLogicalSizes: overrideBackedLogicalSizes,
            fallbackMode: fallbackDescriptor
        )
    }

    private func queryHardwareNativePixelsFromCoreDisplay(displayID: CGDirectDisplayID) -> (width: Int, height: Int)? {
        guard let coreDisplayInfoFn,
              let info = coreDisplayInfoFn(displayID)?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        for key in ["IODisplayEDIDOriginal", "IODisplayEDID"] {
            if let edid = info[key] as? Data,
               let native = EDIDParser.preferredNativePixels(from: edid) {
                return native
            }
        }
        return nil
    }

    private func queryHardwareNativePixelsFromIORegistry(vendorID: UInt32, productID: UInt32) -> (width: Int, height: Int)? {
        guard vendorID > 0, productID > 0 else { return nil }
        for serviceName in ["IOMobileFramebuffer", "AppleCLCD2"] {
            if let appleSilicon = queryHardwareNativePixelsFromFramebufferService(
                serviceName: serviceName,
                vendorID: vendorID,
                productID: productID
            ) {
                return appleSilicon
            }
        }
        return queryHardwareNativePixelsFromEDID(vendorID: vendorID, productID: productID)
    }

    private func queryHardwareNativePixelsFromFramebufferService(
        serviceName: String,
        vendorID: UInt32,
        productID: UInt32
    ) -> (width: Int, height: Int)? {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching(serviceName),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            guard let attrs = IORegistryEntryCreateCFProperty(
                service,
                "DisplayAttributes" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any],
            let prod = attrs["ProductAttributes"] as? [String: Any] else {
                continue
            }
            let regVendor = (prod["LegacyManufacturerID"] as? NSNumber)?.uint32Value
            let regProduct = (prod["ProductID"] as? NSNumber)?.uint32Value
            guard regVendor == vendorID, regProduct == productID else { continue }

            if let nw = (attrs["NativeFormatHorizontalPixels"] as? NSNumber)?.intValue,
               let nh = (attrs["NativeFormatVerticalPixels"] as? NSNumber)?.intValue,
               nw >= 640, nh >= 480 {
                return (nw, nh)
            }
        }
        return nil
    }

    private func queryHardwareNativePixelsFromEDID(vendorID: UInt32, productID: UInt32) -> (width: Int, height: Int)? {
        guard let matching = IOServiceMatching("IODisplayConnect") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            guard let info = IODisplayCreateInfoDictionary(service, IOOptionBits(kIODisplayOnlyPreferredName))?.takeRetainedValue() as? [String: Any] else {
                continue
            }
            let regVendor = (info[kDisplayVendorID] as? NSNumber)?.uint32Value
            let regProduct = (info[kDisplayProductID] as? NSNumber)?.uint32Value
            guard regVendor == vendorID, regProduct == productID else { continue }

            if let edid = info[kIODisplayEDIDKey] as? Data,
               let native = EDIDParser.preferredNativePixels(from: edid) {
                return native
            }
        }
        return nil
    }

    private func extractValidPhysicalRefreshRatesHz(
        modes: [CGDisplayMode],
        nativeSize: (width: Int, height: Int)
    ) -> Set<Int> {
        var rates = Set<Int>()
        for mode in modes where mode.pixelWidth == mode.width && mode.width <= nativeSize.width && mode.refreshRate > 0 {
            rates.insert(Int(mode.refreshRate.rounded()))
        }
        return rates
    }

    private func buildRefreshOptions(
        cgModes: [CGDisplayMode],
        skyLightModes: [SkyLightDisplayService.SkyLightMode],
        modeMeta: [Int32: SkyLightDisplayService.MPModeMetadata],
        activeModeNumber: Int32?,
        currentDescriptor: DisplayModeDescriptor
    ) -> [DisplayRefreshOption] {
        let matchedSL = skyLightModes.filter {
            $0.logicalWidth == currentDescriptor.logicalWidth &&
            $0.logicalHeight == currentDescriptor.logicalHeight &&
            $0.isHiDPI == currentDescriptor.isNativeHiDPI &&
            $0.refreshRate > 0
        }

        if !matchedSL.isEmpty {
            var seen = Set<String>()
            var options: [DisplayRefreshOption] = []
            let sortedSL = matchedSL.sorted { lhs, rhs in
                let lv = modeMeta[lhs.modeNumber]?.isVariableRefreshRate ?? false
                let rv = modeMeta[rhs.modeNumber]?.isVariableRefreshRate ?? false
                if lv != rv { return lv }
                if abs(lhs.refreshRate - rhs.refreshRate) > 0.5 {
                    return lhs.refreshRate > rhs.refreshRate
                }
                let lhsActive = (lhs.modeNumber == activeModeNumber)
                let rhsActive = (rhs.modeNumber == activeModeNumber)
                if lhsActive != rhsActive { return lhsActive }
                return lhs.depth > rhs.depth
            }
            for mode in sortedSL {
                let meta = modeMeta[mode.modeNumber]
                let isVar = meta?.isVariableRefreshRate ?? false
                let rounded = Int(mode.refreshRate.rounded())
                let key = "\(rounded)-\(isVar ? 1 : 0)"
                guard seen.insert(key).inserted else { continue }
                let label = isVar ? (meta?.refreshLabel ?? "\(rounded)Hz (Variable)") : "\(rounded) Hz"
                options.append(DisplayRefreshOption(
                    refreshRate: mode.refreshRate,
                    label: label,
                    modeNumber: mode.modeNumber,
                    isVariable: isVar
                ))
            }
            return options
        }

        let rawRates: [Double] = cgModes
            .filter {
                $0.width == currentDescriptor.logicalWidth &&
                $0.height == currentDescriptor.logicalHeight &&
                ($0.pixelWidth > $0.width) == currentDescriptor.isNativeHiDPI &&
                $0.refreshRate > 0
            }
            .map(\.refreshRate)

        var seen = Set<Int>()
        var options: [DisplayRefreshOption] = []
        for rate in rawRates.sorted(by: >) {
            let rounded = Int(rate.rounded())
            guard seen.insert(rounded).inserted else { continue }
            options.append(DisplayRefreshOption(refreshRate: rate, label: "\(rounded) Hz"))
        }
        return options
    }

    private func buildModeItems(
        skyLightModes: [SkyLightDisplayService.SkyLightMode],
        cgModes: [CGDisplayMode],
        modeMeta: [Int32: SkyLightDisplayService.MPModeMetadata],
        activeModeNumber: Int32?,
        currentDescriptor: DisplayModeDescriptor
    ) -> [DisplayModeItem] {
        var seen = Set<String>()
        var items: [DisplayModeItem] = []

        let sortedSL = skyLightModes
            .filter { $0.logicalWidth >= 800 && $0.logicalHeight >= 600 }
            .sorted { lhs, rhs in
                if lhs.logicalWidth != rhs.logicalWidth { return lhs.logicalWidth > rhs.logicalWidth }
                if lhs.isHiDPI != rhs.isHiDPI { return lhs.isHiDPI }
                if lhs.refreshRate != rhs.refreshRate { return lhs.refreshRate > rhs.refreshRate }
                return lhs.depth > rhs.depth
            }

        for m in sortedSL {
            let meta = modeMeta[m.modeNumber]
            let isVar = meta?.isVariableRefreshRate ?? false
            let roundedHz = Int(m.refreshRate.rounded())
            let dedupKey = "\(m.logicalWidth)x\(m.logicalHeight)-\(m.isHiDPI ? 1 : 0)-\(roundedHz)-\(isVar ? 1 : 0)-\(m.bitsPerSample)"
            guard seen.insert(dedupKey).inserted else { continue }

            let isCurrent = (activeModeNumber == m.modeNumber) || (
                m.logicalWidth == currentDescriptor.logicalWidth &&
                m.logicalHeight == currentDescriptor.logicalHeight &&
                m.isHiDPI == currentDescriptor.isNativeHiDPI &&
                abs(m.refreshRate - currentDescriptor.refreshRate) < 1.0
            )
            let refreshTag = roundedHz > 0 ? (isVar ? "\(roundedHz)Hz VRR" : "\(roundedHz)Hz") : "Auto"
            items.append(DisplayModeItem(
                modeNumber: m.modeNumber,
                logicalWidth: m.logicalWidth,
                logicalHeight: m.logicalHeight,
                pixelWidth: m.pixelWidth,
                pixelHeight: m.pixelHeight,
                refreshRate: m.refreshRate,
                bitsPerSample: m.bitsPerSample,
                isHiDPI: m.isHiDPI,
                isVariable: isVar,
                isDefault: meta?.isDefault ?? false,
                isNative: meta?.isNative ?? false,
                isCurrent: isCurrent,
                refreshTag: refreshTag
            ))
        }

        if items.isEmpty {
            for m in cgModes where m.width >= 800 && m.height >= 600 {
                let isHiDPI = m.pixelWidth > m.width
                let roundedHz = Int(m.refreshRate.rounded())
                let dedupKey = "\(m.width)x\(m.height)-\(isHiDPI ? 1 : 0)-\(roundedHz)"
                guard seen.insert(dedupKey).inserted else { continue }
                let isCurrent = m.width == currentDescriptor.logicalWidth &&
                    m.height == currentDescriptor.logicalHeight &&
                    isHiDPI == currentDescriptor.isNativeHiDPI &&
                    abs(m.refreshRate - currentDescriptor.refreshRate) < 1.0
                items.append(DisplayModeItem(
                    modeNumber: m.ioDisplayModeID,
                    logicalWidth: m.width,
                    logicalHeight: m.height,
                    pixelWidth: m.pixelWidth,
                    pixelHeight: m.pixelHeight,
                    refreshRate: m.refreshRate,
                    bitsPerSample: 8,
                    isHiDPI: isHiDPI,
                    isVariable: false,
                    isDefault: false,
                    isNative: false,
                    isCurrent: isCurrent,
                    refreshTag: roundedHz > 0 ? "\(roundedHz)Hz" : "Auto"
                ))
            }
        }

        return items
    }

    private func buildColorDepthOptions(
        skyLightModes: [SkyLightDisplayService.SkyLightMode],
        currentDescriptor: DisplayModeDescriptor
    ) -> [DisplayColorDepthOption] {
        let matching = skyLightModes.filter {
            $0.logicalWidth == currentDescriptor.logicalWidth &&
            $0.logicalHeight == currentDescriptor.logicalHeight &&
            $0.isHiDPI == currentDescriptor.isNativeHiDPI &&
            abs($0.refreshRate - currentDescriptor.refreshRate) <= 1.5
        }
        let bits = Set(matching.map(\.bitsPerSample))
        return bits.sorted(by: >).map { DisplayColorDepthOption(bitsPerSample: $0) }
    }
}
