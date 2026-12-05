import ColorSync
import CoreGraphics
import Foundation

final class DisplayColorService {
    private var modifiedDisplays = Set<CGDirectDisplayID>()
    private var savedICCURLBeforeAppRule: [CGDirectDisplayID: URL] = [:]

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
                _ = setProfile(url: targetURL, for: displayID)
            }
        } else if let originalURL = savedICCURLBeforeAppRule.removeValue(forKey: displayID) {
            if Self.currentProfileURL(for: displayID)?.standardizedFileURL.path != originalURL.standardizedFileURL.path {
                _ = setProfile(url: originalURL, for: displayID)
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
        return ColorSyncDeviceSetCustomProfiles(deviceClass, uuid, info as CFDictionary)
    }

    @discardableResult
    func resetProfileToFactory(for displayID: CGDirectDisplayID) -> Bool {
        let uuid = CGDisplayCreateUUIDFromDisplayID(displayID).takeRetainedValue()
        let deviceClass = kColorSyncDisplayDeviceClass.takeUnretainedValue()
        let profileKey = kColorSyncDeviceDefaultProfileID.takeUnretainedValue()
        let info: [CFString: Any] = [profileKey: kCFNull as Any]
        return ColorSyncDeviceSetCustomProfiles(deviceClass, uuid, info as CFDictionary)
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
        applyGammaLUT(lut, to: displayID)
    }

    func applyEffectiveColorOutput(_ output: EffectiveColorOutput, to displayID: CGDirectDisplayID) {
        applyGammaLUT(output.buildLUT(entries: 256), to: displayID)
    }

    private func applyGammaLUT(_ lut: GammaLUT, to displayID: CGDirectDisplayID) {
        if lut.isIdentity {
            if modifiedDisplays.remove(displayID) != nil {
                var red = lut.red
                var green = lut.green
                var blue = lut.blue
                _ = CGSetDisplayTransferByTable(displayID, UInt32(red.count), &red, &green, &blue)
            }
            return
        }

        var red = lut.red
        var green = lut.green
        var blue = lut.blue
        let err = CGSetDisplayTransferByTable(displayID, UInt32(red.count), &red, &green, &blue)
        if err == .success {
            modifiedDisplays.insert(displayID)
        }
    }

    func restoreAllColorAdjustments() {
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
