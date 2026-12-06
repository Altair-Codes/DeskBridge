import ColorSync
import CoreGraphics
import Foundation

final class DisplayColorService {
    private var modifiedDisplays = Set<CGDirectDisplayID>()
    private var savedICCURLBeforeAppRule: [CGDirectDisplayID: URL] = [:]
    private var baselineVCGTByDisplay: [CGDirectDisplayID: GammaLUT] = [:]
    private var currentLogicalLUTByDisplay: [CGDirectDisplayID: GammaLUT] = [:]
    private var rampTimers: [CGDirectDisplayID: DispatchSourceTimer] = [:]

    func availableProfiles(for displayID: CGDirectDisplayID) -> [ColorProfileOption] {
        Self.enumerateAvailableProfiles(for: displayID)
    }

    func applyAppICCProfileIfNeeded(targetPath: String?, for displayID: CGDirectDisplayID) {
        if let targetPath, !targetPath.isEmpty {
            if savedICCURLBeforeAppRule[displayID] == nil, let current = Self.currentProfileURL(for: displayID) {
                savedICCURLBeforeAppRule[displayID] = current
            }
            let targetURL = URL(fileURLWithPath: targetPath)
            if Self.currentProfileURL(for: displayID)?.standardizedFileURL.path != targetURL.standardizedFileURL.path {
                if setProfile(url: targetURL, for: displayID) {
                    invalidateBaselineCache(for: displayID)
                }
            }
        } else if let originalURL = savedICCURLBeforeAppRule.removeValue(forKey: displayID) {
            if Self.currentProfileURL(for: displayID)?.standardizedFileURL.path != originalURL.standardizedFileURL.path {
                if setProfile(url: originalURL, for: displayID) {
                    invalidateBaselineCache(for: displayID)
                }
            }
        }
    }

    func restoreAllAppICCProfiles() {
        let snapshot = savedICCURLBeforeAppRule
        savedICCURLBeforeAppRule.removeAll()
        for (displayID, originalURL) in snapshot {
            _ = setProfile(url: originalURL, for: displayID)
        }
    }

    static func enumerateAvailableProfiles(for displayID: CGDirectDisplayID) -> [ColorProfileOption] {
        let currentURL = currentProfileURL(for: displayID)

        final class Collector {
            var items: [(name: String, url: URL)] = []
        }

        let collector = Collector()
        let pointer = Unmanaged.passUnretained(collector).toOpaque()
        let callback: ColorSyncProfileIterateCallback = { infoDict, userInfo in
            guard let infoDict, let userInfo else { return true }
            let bag = Unmanaged<Collector>.fromOpaque(userInfo).takeUnretainedValue()
            let dict = infoDict as NSDictionary

            let classKey = kColorSyncProfileClass.takeUnretainedValue() as String
            let spaceKey = kColorSyncProfileColorSpace.takeUnretainedValue() as String
            let validKey = kColorSyncProfileIsValid.takeUnretainedValue() as String
            let urlKey = kColorSyncProfileURL.takeUnretainedValue() as String
            let descKey = kColorSyncProfileDescription.takeUnretainedValue() as String

            let profileClass = dict[classKey] as? String
            let colorSpace = dict[spaceKey] as? String
            let isValid = (dict[validKey] as? Bool) ?? true
            guard isValid,
                  colorSpace == "RGB ",
                  profileClass == "mntr" || profileClass == "spac" else {
                return true
            }
            guard let url = dict[urlKey] as? URL else { return true }
            let desc = (dict[descKey] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (desc?.isEmpty == false ? desc! : url.deletingPathExtension().lastPathComponent)
            bag.items.append((name: name, url: url))
            return true
        }

        var seed: UInt32 = 0
        let waitKey = kColorSyncWaitForCacheReply.takeUnretainedValue() as String
        let options = [waitKey: kCFBooleanTrue as Any] as CFDictionary
        ColorSyncIterateInstalledProfilesWithOptions(callback, &seed, pointer, options, nil)

        var seen = Set<String>()
        var optionsList: [ColorProfileOption] = []
        for item in collector.items {
            guard seen.insert(item.url.path).inserted else { continue }
            let isCurrent = currentURL?.standardizedFileURL.path == item.url.standardizedFileURL.path
            optionsList.append(ColorProfileOption(name: item.name, url: item.url, isCurrent: isCurrent))
        }

        if let currentURL, !seen.contains(currentURL.path) {
            optionsList.insert(
                ColorProfileOption(
                    name: currentURL.deletingPathExtension().lastPathComponent,
                    url: currentURL,
                    isCurrent: true
                ),
                at: 0
            )
        }

        return optionsList.sorted {
            if $0.isCurrent != $1.isCurrent { return $0.isCurrent }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    @discardableResult
    func setProfile(url: URL, for displayID: CGDirectDisplayID) -> Bool {
        let uuid = CGDisplayCreateUUIDFromDisplayID(displayID).takeRetainedValue()
        let deviceClass = kColorSyncDisplayDeviceClass.takeUnretainedValue()
        let profileKey = kColorSyncDeviceDefaultProfileID.takeUnretainedValue()
        let info: [CFString: Any] = [profileKey: url as CFURL]
        let ok = ColorSyncDeviceSetCustomProfiles(deviceClass, uuid, info as CFDictionary)
        if ok {
            invalidateBaselineCache(for: displayID)
        }
        return ok
    }

    @discardableResult
    func resetProfileToFactory(for displayID: CGDirectDisplayID) -> Bool {
        let uuid = CGDisplayCreateUUIDFromDisplayID(displayID).takeRetainedValue()
        let deviceClass = kColorSyncDisplayDeviceClass.takeUnretainedValue()
        let profileKey = kColorSyncDeviceDefaultProfileID.takeUnretainedValue()
        let info: [CFString: Any] = [profileKey: kCFNull as Any]
        let ok = ColorSyncDeviceSetCustomProfiles(deviceClass, uuid, info as CFDictionary)
        if ok {
            invalidateBaselineCache(for: displayID)
        }
        return ok
    }

    func invalidateBaselineCache(for displayID: CGDirectDisplayID) {
        cancelRamp(for: displayID)
        baselineVCGTByDisplay.removeValue(forKey: displayID)
        currentLogicalLUTByDisplay.removeValue(forKey: displayID)
        modifiedDisplays.remove(displayID)
    }

    func applySoftwareAdjustments(
        displayID: CGDirectDisplayID,
        softwareBrightness: Double,
        colorAdjustEnabled: Bool,
        kelvin: Double,
        gamma: Double
    ) {
        let effectiveKelvin = colorAdjustEnabled ? kelvin : ColorTemperatureMath.neutralKelvin
        let effectiveGamma = colorAdjustEnabled ? gamma : 1.0
        let lut = ColorTemperatureMath.buildGammaLUT(
            entries: 256,
            brightness: softwareBrightness,
            gamma: effectiveGamma,
            kelvin: effectiveKelvin
        )
        applyLogicalLUT(lut, to: displayID, transitionDuration: 0)
    }

    func applyEffectiveColorOutput(
        _ output: EffectiveColorOutput,
        to displayID: CGDirectDisplayID,
        transitionDuration: TimeInterval = 0
    ) {
        applyLogicalLUT(output.buildLUT(entries: 256), to: displayID, transitionDuration: transitionDuration)
    }

    private func applyLogicalLUT(
        _ targetLUT: GammaLUT,
        to displayID: CGDirectDisplayID,
        transitionDuration: TimeInterval
    ) {
        cancelRamp(for: displayID)
        let baseline = captureBaselineVCGTIfNeeded(for: displayID)
        let startLUT = currentLogicalLUTByDisplay[displayID] ?? GammaLUT.identity(entries: targetLUT.red.count)

        if transitionDuration <= 0.05 || startLUT == targetLUT {
            writeComposedLUT(targetLUT, over: baseline, to: displayID)
            return
        }

        let startTime = CFAbsoluteTimeGetCurrent()
        let duration = min(max(transitionDuration, 0.2), 6.0)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(40), leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            let progress = min(max(elapsed / duration, 0.0), 1.0)
            let frameLUT = GammaLUT.interpolated(from: startLUT, to: targetLUT, progress: progress)
            self.writeComposedLUT(frameLUT, over: baseline, to: displayID)
            if progress >= 1.0 {
                self.cancelRamp(for: displayID)
            }
        }
        rampTimers[displayID] = timer
        timer.resume()
    }

    private func writeComposedLUT(_ logicalLUT: GammaLUT, over baseline: GammaLUT, to displayID: CGDirectDisplayID) {
        if logicalLUT.isIdentity {
            currentLogicalLUTByDisplay.removeValue(forKey: displayID)
            if modifiedDisplays.remove(displayID) != nil {
                var red = baseline.red
                var green = baseline.green
                var blue = baseline.blue
                _ = CGSetDisplayTransferByTable(displayID, UInt32(red.count), &red, &green, &blue)
            }
            return
        }

        let composed = logicalLUT.composed(over: baseline)
        var red = composed.red
        var green = composed.green
        var blue = composed.blue
        let err = CGSetDisplayTransferByTable(displayID, UInt32(red.count), &red, &green, &blue)
        if err == .success {
            modifiedDisplays.insert(displayID)
            currentLogicalLUTByDisplay[displayID] = logicalLUT
        }
    }

    private func captureBaselineVCGTIfNeeded(for displayID: CGDirectDisplayID) -> GammaLUT {
        if let cached = baselineVCGTByDisplay[displayID] {
            return cached
        }
        // 若当前屏已被 DeskBridge 修改，不再重复捕获被修改过的表作为基线
        if modifiedDisplays.contains(displayID) {
            return GammaLUT.identity(entries: 256)
        }
        let capacity = max(256, min(Int(CGDisplayGammaTableCapacity(displayID)), 4096))
        var red = [CGGammaValue](repeating: 0, count: capacity)
        var green = [CGGammaValue](repeating: 0, count: capacity)
        var blue = [CGGammaValue](repeating: 0, count: capacity)
        var sampleCount: UInt32 = 0
        let err = CGGetDisplayTransferByTable(displayID, UInt32(capacity), &red, &green, &blue, &sampleCount)
        let count = Int(sampleCount)
        guard err == .success, count >= 2, count <= capacity else {
            let fallback = GammaLUT.identity(entries: 256)
            baselineVCGTByDisplay[displayID] = fallback
            return fallback
        }

        let rSlice = Array(red.prefix(count))
        let gSlice = Array(green.prefix(count))
        let bSlice = Array(blue.prefix(count))
        let denom = Float(count - 1)
        var isLinear = true
        for i in 0..<count {
            let expected = Float(i) / denom
            if abs(rSlice[i] - expected) > 0.004
                || abs(gSlice[i] - expected) > 0.004
                || abs(bSlice[i] - expected) > 0.004 {
                isLinear = false
                break
            }
        }

        let baseline = GammaLUT(red: rSlice, green: gSlice, blue: bSlice, isIdentity: isLinear)
        baselineVCGTByDisplay[displayID] = baseline
        return baseline
    }

    private func cancelRamp(for displayID: CGDirectDisplayID) {
        if let timer = rampTimers.removeValue(forKey: displayID) {
            timer.cancel()
        }
    }

    func restoreAllColorAdjustments() {
        for displayID in Array(rampTimers.keys) {
            cancelRamp(for: displayID)
        }
        currentLogicalLUTByDisplay.removeAll()
        baselineVCGTByDisplay.removeAll()
        restoreAllAppICCProfiles()
        guard !modifiedDisplays.isEmpty else { return }
        modifiedDisplays.removeAll()
        CGDisplayRestoreColorSyncSettings()
    }

    private static func currentProfileURL(for displayID: CGDirectDisplayID) -> URL? {
        let uuid = CGDisplayCreateUUIDFromDisplayID(displayID).takeRetainedValue()
        let deviceClass = kColorSyncDisplayDeviceClass.takeUnretainedValue()
        guard let info = ColorSyncDeviceCopyDeviceInfo(deviceClass, uuid)?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        let defaultIDKey = kColorSyncDeviceDefaultProfileID.takeUnretainedValue() as String
        let customKey = kColorSyncCustomProfiles.takeUnretainedValue() as String
        let factoryKey = kColorSyncFactoryProfiles.takeUnretainedValue() as String
        let urlKey = kColorSyncDeviceProfileURL.takeUnretainedValue() as String

        if let custom = info[customKey] as? [String: Any],
           let url = custom["1"] as? URL ?? custom.values.compactMap({ $0 as? URL }).first {
            return url
        }
        if let factory = info[factoryKey] as? [String: Any] {
            let profileID = (factory[defaultIDKey] as? String) ?? "1"
            if let entry = factory[profileID] as? [String: Any],
               let url = entry[urlKey] as? URL {
                return url
            }
        }
        return nil
    }
}
