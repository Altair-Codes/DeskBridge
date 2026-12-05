import AppKit
import CoreGraphics
import Foundation
import IOKit
import IOKit.graphics

final class DisplayManager {
    private typealias DisplayServicesCanChangeFn = @convention(c) (CGDirectDisplayID) -> Bool
    private typealias DisplayServicesGetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias DisplayServicesSetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private let ddcController = DDCController()
    private let colorService = DisplayColorService()
    private let overrideService = NativeHiDPIOverrideService()
    private let skyLight = SkyLightDisplayService.shared

    private let canChangeBrightnessFn: DisplayServicesCanChangeFn?
    private let getBrightnessFn: DisplayServicesGetBrightnessFn?
    private let setBrightnessFn: DisplayServicesSetBrightnessFn?

    private let onDisplaysChanged: @Sendable (_ topologyChanged: Bool) -> Void
    private var reconfigDebounce: DispatchWorkItem?
    private var lastOnlineDisplayIDs: Set<CGDirectDisplayID> = []
    private var appliedColorSignature: [CGDirectDisplayID: String] = [:]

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

        // 仅检查上次软重连是否因断电/强退中断，绝不自动切换任何分辨率或缩放档位
        Task { [skyLight, onDisplaysChanged] in
            await skyLight.recoverStrandedDisplaysIfNeeded()
            onDisplaysChanged(true)
        }
    }

    deinit {
        reconfigDebounce?.cancel()
        CGDisplayRemoveReconfigurationCallback(Self.reconfigCallback, Unmanaged.passUnretained(self).toOpaque())
    }

    private func scheduleReconfigurationRefresh() {
        reconfigDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let currentSet = Set(self.fetchOnlineDisplayIDs())
            let topologyChanged = (currentSet != self.lastOnlineDisplayIDs)
            if topologyChanged {
                self.ddcController.invalidateCache()
                self.ddcSupportCache = self.ddcSupportCache.filter { currentSet.contains($0.key) }
                self.appliedColorSignature = self.appliedColorSignature.filter { currentSet.contains($0.key) }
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
        let physicalIDs = fetchOnlineDisplayIDs()
        lastOnlineDisplayIDs = Set(physicalIDs)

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
            let cgDescriptors = allCGModes.map {
                DisplayModeDescriptor(
                    logicalWidth: $0.width,
                    logicalHeight: $0.height,
                    pixelWidth: $0.pixelWidth,
                    pixelHeight: $0.pixelHeight,
                    refreshRate: $0.refreshRate
                )
            }

            // 优先从 IOMobileFramebuffer 读取 EDID 真实硬件原生像素，防止 Override 8 字节 2× 缓冲被误判为面板物理像素
            let nativeSize = resolveNativePixels(
                vendorID: vendor,
                productID: model,
                modes: cgDescriptors,
                fallbackMode: currentCGMode,
                displayID: displayID
            )
            let validHzSet = extractValidPhysicalRefreshRatesHz(modes: allCGModes, nativeSize: nativeSize)
            let skyLightModes = isBuiltIn ? [] : skyLight.usableModes(for: displayID, validRefreshRatesHz: validHzSet)

            var mergedDescriptors = cgDescriptors
            mergedDescriptors.append(contentsOf: skyLightModes.map(\.descriptor))

            let activeSLMode = isBuiltIn ? nil : skyLight.activeSkyLightMode(
                for: displayID,
                ioDisplayModeID: currentCGMode?.ioDisplayModeID
            )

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

            let overrideStatus = isBuiltIn ? .notInstalled : overrideService.inspectStatus(vendorID: vendor, productID: model)
            let isPhysicallyMirrored = CGDisplayIsInMirrorSet(displayID) != 0
            let arrangementRole = DisplayRoleClassifier.classify(
                isMain: isMain,
                isPhysicallyMirrored: isPhysicallyMirrored,
                totalPhysicalDisplayCount: physicalIDs.count
            )

            let refreshOptions = buildRefreshOptions(
                cgModes: allCGModes,
                skyLightModes: skyLightModes,
                currentDescriptor: currentDescriptor
            )
            let sizeMM = CGDisplayScreenSize(displayID)
            let canSoftReconnect = !isBuiltIn && skyLight.canSoftReconnect(displayID: displayID)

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
                physicalSizeMM: sizeMM,
                isCurrentlyHiDPI: currentDescriptor.isNativeHiDPI,
                canSoftReconnect: canSoftReconnect,
                brightnessMode: brightnessMode,
                brightness: brightnessValue,
                supportsDDCContrast: contrastState.supported,
                ddcContrast: contrastState.value,
                refreshOptions: refreshOptions,
                hiDPIEvaluation: evaluation,
                overrideStatus: overrideStatus,
                colorAdjustEnabled: pref.colorAdjustEnabled,
                colorTemperatureKelvin: pref.colorTemperatureKelvin,
                gammaAdjust: pref.gammaAdjust
            )
            displays.append(info)

            let swBrightness = effectiveSoftwareBrightness(
                mode: brightnessMode,
                displayBrightness: brightnessValue
            )
            let needsSoftwareLUT = swBrightness < 0.995 || pref.colorAdjustEnabled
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
    /// 2. 否则写入 BetterDisplay 同款成对 Override 配置 -> 若双屏在线自动软重连重载 -> 自动切入原分辨率 2× HiDPI。
    func enableInPlaceNativeHiDPI(for display: DisplayInfo) async throws -> String {
        let targetW = display.inPlaceTargetWidth
        let targetH = display.inPlaceTargetHeight

        // 路径 1：系统或 SkyLight 隐藏表已具备该分辨率 2× HiDPI，直接无损切入
        if switchDisplayMode(
            displayID: display.id,
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight,
            logicalWidth: targetW,
            logicalHeight: targetH,
            hiDPI: true,
            preferredRefreshRate: display.refreshRate
        ) {
            return "已在保持 \(targetW) × \(targetH) 原分辨率不变的情况下开启系统原生 HiDPI。"
        }

        // 路径 2：需先安装（或升级旧版不完整的）成对 Override Plist
        var resolutions = display.hiDPIEvaluation.recommendedOverrideResolutions
        let targetItem = CustomLogicalResolution(width: (targetW / 2) * 2, height: (targetH / 2) * 2)
        if !resolutions.contains(targetItem) {
            resolutions.insert(targetItem, at: 0)
        }

        if !display.overrideStatus.isValidInstalled {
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
            let restoredID = try await skyLight.softReconnect(displayID: display.id)
            if switchDisplayMode(
                displayID: restoredID,
                nativeWidth: display.nativePixelWidth,
                nativeHeight: display.nativePixelHeight,
                logicalWidth: targetW,
                logicalHeight: targetH,
                hiDPI: true,
                preferredRefreshRate: display.refreshRate
            ) {
                return "已自动重载显示配置，并在保持 \(targetW) × \(targetH) 原分辨率不变的情况下开启原生 HiDPI。"
            }
            return "原生 HiDPI 配置已加载，但当前硬件带宽未开放 \(targetW * 2) × \(targetH * 2) 帧缓冲（未改动您当前的 \(display.logicalWidth) × \(display.logicalHeight) 分辨率，可展开下方可选档位按需切换）。"
        }

        // 路径 2B：单屏连接（如单屏 Mac mini / 合盖模式），不自动断屏，提示重插一次视频线后点击开启
        return "系统原生 HiDPI 配置已就绪。因当前仅连接这一台屏幕，为避免黑屏未执行软件断连——请重插一次显示器视频线（或注销重登），再点一次按钮即可在 \(targetW) × \(targetH) 原分辨率下开启 HiDPI。"
    }

    /// 对已写入 Override 但尚未重载的外接屏单独执行一次安全软重连并切入原分辨率 HiDPI
    func softReconnectAndActivateInPlaceHiDPI(for display: DisplayInfo) async throws -> String {
        let targetW = display.inPlaceTargetWidth
        let targetH = display.inPlaceTargetHeight
        let restoredID = try await skyLight.softReconnect(displayID: display.id)
        if switchDisplayMode(
            displayID: restoredID,
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight,
            logicalWidth: targetW,
            logicalHeight: targetH,
            hiDPI: true,
            preferredRefreshRate: display.refreshRate
        ) {
            return "软重连完成，已在 \(targetW) × \(targetH) 原分辨率下开启原生 HiDPI。"
        }
        return "软重连完成，显示模式列表已刷新。"
    }

    func applyHiDPIPreset(_ preset: HiDPIPreset, for display: DisplayInfo) -> Bool {
        return switchDisplayMode(
            displayID: display.id,
            nativeWidth: display.nativePixelWidth,
            nativeHeight: display.nativePixelHeight,
            logicalWidth: preset.logicalWidth,
            logicalHeight: preset.logicalHeight,
            hiDPI: true,
            preferredRefreshRate: display.refreshRate
        )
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
        colorService.setProfile(url: profile.url, for: displayID)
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
        ddcController.cancelPendingWrites()
    }

    func shutdownCleanup() {
        colorService.restoreAllColorAdjustments()
    }

    // MARK: - Private Mode & Hardware Helpers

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

    /// 优先通过 Apple Silicon `IOMobileFramebuffer` 的 `DisplayAttributes` 读取硬件 EDID 原生像素；
    /// 避免在写入 8 字节 `[5120, 2880]` 缓冲条目后，将 2K 显示器误判为 5K 物理屏。
    private func resolveNativePixels(
        vendorID: UInt32,
        productID: UInt32,
        modes: [DisplayModeDescriptor],
        fallbackMode: CGDisplayMode?,
        displayID: CGDirectDisplayID
    ) -> (width: Int, height: Int) {
        if let hw = queryHardwareNativePixelsFromIORegistry(vendorID: vendorID, productID: productID) {
            return hw
        }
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

    private func queryHardwareNativePixelsFromIORegistry(vendorID: UInt32, productID: UInt32) -> (width: Int, height: Int)? {
        guard vendorID > 0, productID > 0 else { return nil }
        if let appleSilicon = queryHardwareNativePixelsFromMobileFramebuffer(vendorID: vendorID, productID: productID) {
            return appleSilicon
        }
        return queryHardwareNativePixelsFromEDID(vendorID: vendorID, productID: productID)
    }

    private func queryHardwareNativePixelsFromMobileFramebuffer(vendorID: UInt32, productID: UInt32) -> (width: Int, height: Int)? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebuffer"), &iterator) == KERN_SUCCESS else {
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
        currentDescriptor: DisplayModeDescriptor
    ) -> [DisplayRefreshOption] {
        var rawRates: [Double] = cgModes
            .filter {
                $0.width == currentDescriptor.logicalWidth &&
                $0.height == currentDescriptor.logicalHeight &&
                ($0.pixelWidth > $0.width) == currentDescriptor.isNativeHiDPI &&
                $0.refreshRate > 0
            }
            .map(\.refreshRate)

        if rawRates.isEmpty {
            rawRates = skyLightModes
                .filter {
                    $0.logicalWidth == currentDescriptor.logicalWidth &&
                    $0.logicalHeight == currentDescriptor.logicalHeight &&
                    $0.isHiDPI == currentDescriptor.isNativeHiDPI &&
                    $0.refreshRate > 0
                }
                .map(\.refreshRate)
        }

        var seen = Set<Int>()
        var options: [DisplayRefreshOption] = []
        for rate in rawRates.sorted(by: >) {
            let rounded = Int(rate.rounded())
            guard seen.insert(rounded).inserted else { continue }
            options.append(DisplayRefreshOption(refreshRate: rate, label: "\(rounded) Hz"))
        }
        return options
    }
}
