import Foundation

public enum KeyboardMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case windows, mac, unchanged
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .windows: return "Mac 键位布局"
        case .mac: return "Mac 原生"
        case .unchanged: return "完全原样"
        }
    }
    // USB HID keyboard usages, represented independently of platform key codes.
    public var mappings: [KeyMapping] {
        switch self {
        case .windows:
            return [
                KeyMapping(source: 0xe2, destination: 0xe3),
                KeyMapping(source: 0xe3, destination: 0xe2),
                KeyMapping(source: 0xe6, destination: 0xe7),
                KeyMapping(source: 0xe7, destination: 0xe6)
            ]
        case .mac, .unchanged:
            return []
        }
    }
}

public struct KeyMapping: Codable, Equatable, Hashable, Sendable {
    public let source: UInt64
    public let destination: UInt64
    public init(source: UInt64, destination: UInt64) {
        self.source = source
        self.destination = destination
    }
}

public struct KeyboardDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let vendorID: Int?
    public let productID: Int?
    public let locationID: Int?
    public let transport: String
    public let builtIn: Bool?

    public init(id: String, name: String, vendorID: Int?, productID: Int?, locationID: Int?, transport: String, builtIn: Bool?) {
        self.id = id
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.locationID = locationID
        self.transport = transport
        self.builtIn = builtIn
    }

    public var matchingIdentity: DeviceIdentity? {
        guard builtIn != true,
              let vendorID, vendorID > 0,
              let productID, productID > 0,
              let locationID, locationID > 0 else {
            return nil
        }
        let isBluetooth = transport.localizedCaseInsensitiveContains("bluetooth")
        let isAppleInternalName = name.localizedCaseInsensitiveContains("Apple Internal")
            || (vendorID == 0x05AC && name.localizedCaseInsensitiveContains("Internal"))
        let isExternalUSB = transport.caseInsensitiveCompare("USB") == .orderedSame && !isAppleInternalName
        guard builtIn == false || (builtIn == nil && (isBluetooth || isExternalUSB)) else {
            return nil
        }
        return DeviceIdentity(vendorID: vendorID, productID: productID, locationID: locationID)
    }
}

public struct DeviceIdentity: Codable, Equatable, Hashable, Sendable {
    public let vendorID: Int
    public let productID: Int
    public let locationID: Int

    public init(vendorID: Int, productID: Int, locationID: Int) {
        self.vendorID = vendorID
        self.productID = productID
        self.locationID = locationID
    }

    public func isUnique(in devices: [KeyboardDevice]) -> Bool {
        // Include internal and unknown devices in collision detection.
        devices.filter { $0.vendorID == vendorID && $0.productID == productID && $0.locationID == locationID }.count == 1
    }

    public func isCompatibleGroup(in devices: [KeyboardDevice]) -> Bool {
        let matches = devices.filter { $0.vendorID == vendorID && $0.productID == productID && $0.locationID == locationID }
        guard let first = matches.first, first.matchingIdentity == self else {
            return false
        }
        return matches.allSatisfy {
            $0.matchingIdentity == self
                && $0.name == first.name
                && $0.transport == first.transport
                && $0.builtIn == first.builtIn
        }
    }
}

public enum ThemePreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case liquidGlass
    case classic

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .auto: return "跟随系统版本"
        case .liquidGlass: return "液态玻璃（macOS 26+）"
        case .classic: return "经典无毛玻璃"
        }
    }
}

public struct CustomLogicalResolution: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { "\(width)x\(height)" }
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

public struct DisplayPreference: Codable, Equatable, Sendable {
    public var softwareBrightness: Double
    public var colorTemperatureKelvin: Double
    public var gammaAdjust: Double
    public var colorAdjustEnabled: Bool
    public var hiDPIEnabled: Bool
    public var preferredHiDPIWidth: Int?
    public var preferredHiDPIHeight: Int?
    public var customHiDPIResolutions: [CustomLogicalResolution]
    public var combinedBrightnessEnabled: Bool

    public init(
        softwareBrightness: Double = 1.0,
        colorTemperatureKelvin: Double = 6500,
        gammaAdjust: Double = 1.0,
        colorAdjustEnabled: Bool = false,
        hiDPIEnabled: Bool = false,
        preferredHiDPIWidth: Int? = nil,
        preferredHiDPIHeight: Int? = nil,
        customHiDPIResolutions: [CustomLogicalResolution] = [],
        combinedBrightnessEnabled: Bool = true
    ) {
        self.softwareBrightness = softwareBrightness
        self.colorTemperatureKelvin = colorTemperatureKelvin
        self.gammaAdjust = gammaAdjust
        self.colorAdjustEnabled = colorAdjustEnabled
        self.hiDPIEnabled = hiDPIEnabled
        self.preferredHiDPIWidth = preferredHiDPIWidth
        self.preferredHiDPIHeight = preferredHiDPIHeight
        self.customHiDPIResolutions = customHiDPIResolutions
        self.combinedBrightnessEnabled = combinedBrightnessEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case softwareBrightness
        case colorTemperatureKelvin
        case gammaAdjust
        case colorAdjustEnabled
        case hiDPIEnabled
        case preferredHiDPIWidth
        case preferredHiDPIHeight
        case customHiDPIResolutions
        case combinedBrightnessEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        softwareBrightness = try container.decodeIfPresent(Double.self, forKey: .softwareBrightness) ?? 1.0
        colorTemperatureKelvin = try container.decodeIfPresent(Double.self, forKey: .colorTemperatureKelvin) ?? 6500
        gammaAdjust = try container.decodeIfPresent(Double.self, forKey: .gammaAdjust) ?? 1.0
        colorAdjustEnabled = try container.decodeIfPresent(Bool.self, forKey: .colorAdjustEnabled) ?? false
        hiDPIEnabled = try container.decodeIfPresent(Bool.self, forKey: .hiDPIEnabled) ?? false
        preferredHiDPIWidth = try container.decodeIfPresent(Int.self, forKey: .preferredHiDPIWidth)
        preferredHiDPIHeight = try container.decodeIfPresent(Int.self, forKey: .preferredHiDPIHeight)
        customHiDPIResolutions = try container.decodeIfPresent([CustomLogicalResolution].self, forKey: .customHiDPIResolutions) ?? []
        combinedBrightnessEnabled = try container.decodeIfPresent(Bool.self, forKey: .combinedBrightnessEnabled) ?? true
    }
}

public struct MouseScrollPreference: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var reverseVertical: Bool
    public var reverseHorizontal: Bool
    public var smoothScrolling: Bool
    public var stepSize: Double
    public var smoothDurationMs: Double
    public var speedMultiplier: Double
    public var shiftHorizontalScroll: Bool
    public var excludedBundleIDs: [String]

    public init(
        enabled: Bool = false,
        reverseVertical: Bool = true,
        reverseHorizontal: Bool = false,
        smoothScrolling: Bool = true,
        stepSize: Double = 32.0,
        smoothDurationMs: Double = 220.0,
        speedMultiplier: Double = 1.0,
        shiftHorizontalScroll: Bool = true,
        excludedBundleIDs: [String] = []
    ) {
        self.enabled = enabled
        self.reverseVertical = reverseVertical
        self.reverseHorizontal = reverseHorizontal
        self.smoothScrolling = smoothScrolling
        self.stepSize = stepSize
        self.smoothDurationMs = smoothDurationMs
        self.speedMultiplier = speedMultiplier
        self.shiftHorizontalScroll = shiftHorizontalScroll
        self.excludedBundleIDs = excludedBundleIDs
    }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case reverseVertical
        case reverseHorizontal
        case smoothScrolling
        case stepSize
        case smoothDurationMs
        case speedMultiplier
        case shiftHorizontalScroll
        case excludedBundleIDs
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case global
        case applications
    }

    private struct LegacyGlobal: Decodable {
        let reverseVertical: Bool?
        let reverseHorizontal: Bool?
        let smoothVertical: Bool?
        let duration: Double?
        let speed: Double?
    }

    private struct LegacyApplication: Decodable {
        let enabled: Bool?
        let bundleID: String?
        let bundleIdentifier: String?
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let legacyGlobal = try legacyContainer.decodeIfPresent(LegacyGlobal.self, forKey: .global)
        let legacyApps = try legacyContainer.decodeIfPresent([LegacyApplication].self, forKey: .applications)

        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        reverseVertical = try container.decodeIfPresent(Bool.self, forKey: .reverseVertical)
            ?? legacyGlobal?.reverseVertical
            ?? true
        reverseHorizontal = try container.decodeIfPresent(Bool.self, forKey: .reverseHorizontal)
            ?? legacyGlobal?.reverseHorizontal
            ?? false
        smoothScrolling = try container.decodeIfPresent(Bool.self, forKey: .smoothScrolling)
            ?? legacyGlobal?.smoothVertical
            ?? true
        stepSize = try container.decodeIfPresent(Double.self, forKey: .stepSize) ?? 32.0

        if let ms = try container.decodeIfPresent(Double.self, forKey: .smoothDurationMs) {
            smoothDurationMs = ms
        } else if let rawDuration = legacyGlobal?.duration, rawDuration > 0, rawDuration.isFinite {
            let scaledMs = rawDuration <= 5.0 ? rawDuration * 1000.0 : rawDuration
            smoothDurationMs = min(max(scaledMs, 100.0), 450.0)
        } else {
            smoothDurationMs = 220.0
        }

        if let mult = try container.decodeIfPresent(Double.self, forKey: .speedMultiplier) {
            speedMultiplier = mult
        } else if let rawSpeed = legacyGlobal?.speed, rawSpeed.isFinite {
            speedMultiplier = min(max(rawSpeed, 0.5), 3.0)
        } else {
            speedMultiplier = 1.0
        }

        shiftHorizontalScroll = try container.decodeIfPresent(Bool.self, forKey: .shiftHorizontalScroll) ?? true

        if let excluded = try container.decodeIfPresent([String].self, forKey: .excludedBundleIDs) {
            excludedBundleIDs = excluded
        } else if let legacyApps {
            var seen = Set<String>()
            var result: [String] = []
            for app in legacyApps where app.enabled == false {
                let candidate = (app.bundleID ?? app.bundleIdentifier ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidate.isEmpty else { continue }
                if seen.insert(candidate.lowercased()).inserted {
                    result.append(candidate)
                }
            }
            excludedBundleIDs = result
        } else {
            excludedBundleIDs = []
        }
    }
}

public struct UpdatePreference: Codable, Equatable, Sendable {
    public static let defaultRepository = "Altair-Codes/DeskBridge"

    public var repository: String
    public var autoCheckOnLaunch: Bool
    public var skippedVersion: String?

    public init(
        repository: String = UpdatePreference.defaultRepository,
        autoCheckOnLaunch: Bool = true,
        skippedVersion: String? = nil
    ) {
        self.repository = Self.defaultRepository
        self.autoCheckOnLaunch = autoCheckOnLaunch
        self.skippedVersion = skippedVersion
    }

    private enum CodingKeys: String, CodingKey {
        case repository
        case autoCheckOnLaunch
        case skippedVersion
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repository = Self.defaultRepository
        autoCheckOnLaunch = try container.decodeIfPresent(Bool.self, forKey: .autoCheckOnLaunch) ?? true
        skippedVersion = try container.decodeIfPresent(String.self, forKey: .skippedVersion)
    }
}

public struct Configuration: Codable, Equatable, Sendable {
    public static let currentVersion = 3
    public var schemaVersion: Int = currentVersion
    public var selectedDevice: DeviceIdentity?
    public var preferredMode: KeyboardMode = .unchanged
    public var onboardingComplete: Bool = false
    public var themePreference: ThemePreference = .auto
    public var displayPreferences: [String: DisplayPreference] = [:]
    public var mouseScroll: MouseScrollPreference = MouseScrollPreference()
    public var singleKeyMappings: [SingleKeyRule] = SingleKeyRule.defaultMacLayout
    public var singleKeyMappingEnabled: Bool = false
    public var shortcutMapping: ShortcutMappingPreference = ShortcutMappingPreference()
    public var showMenuBarIcon: Bool = true
    public var showDockIcon: Bool = false
    public var update: UpdatePreference = UpdatePreference()

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case selectedDevice
        case preferredMode
        case onboardingComplete
        case themePreference
        case displayPreferences
        case mouseScroll
        case singleKeyMappings
        case singleKeyMappingEnabled
        case shortcutMapping
        case showMenuBarIcon
        case showDockIcon
        case update
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case enabledDevices
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let rawVersion = try container.decode(Int.self, forKey: .schemaVersion)
        guard (1...Self.currentVersion).contains(rawVersion) else {
            throw ConfigurationError.unsupportedVersion(rawVersion)
        }
        schemaVersion = Self.currentVersion
        let decodedSelected = try container.decodeIfPresent(DeviceIdentity.self, forKey: .selectedDevice)
        let legacyEnabled = try legacyContainer.decodeIfPresent([DeviceIdentity].self, forKey: .enabledDevices)
        selectedDevice = decodedSelected ?? legacyEnabled?.first
        preferredMode = try container.decodeIfPresent(KeyboardMode.self, forKey: .preferredMode) ?? .unchanged
        onboardingComplete = try container.decodeIfPresent(Bool.self, forKey: .onboardingComplete) ?? false
        themePreference = try container.decodeIfPresent(ThemePreference.self, forKey: .themePreference) ?? .auto
        displayPreferences = try container.decodeIfPresent([String: DisplayPreference].self, forKey: .displayPreferences) ?? [:]
        mouseScroll = try container.decodeIfPresent(MouseScrollPreference.self, forKey: .mouseScroll) ?? MouseScrollPreference()
        singleKeyMappings = try container.decodeIfPresent([SingleKeyRule].self, forKey: .singleKeyMappings) ?? SingleKeyRule.defaultMacLayout
        singleKeyMappingEnabled = try container.decodeIfPresent(Bool.self, forKey: .singleKeyMappingEnabled) ?? false
        shortcutMapping = try container.decodeIfPresent(ShortcutMappingPreference.self, forKey: .shortcutMapping) ?? ShortcutMappingPreference()
        showMenuBarIcon = try container.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? true
        showDockIcon = try container.decodeIfPresent(Bool.self, forKey: .showDockIcon) ?? false
        update = try container.decodeIfPresent(UpdatePreference.self, forKey: .update) ?? UpdatePreference()
    }
}

public enum ConfigurationError: LocalizedError, Sendable {
    case unsupportedVersion(Int)
    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version): return "不支持的配置版本：\(version)"
        }
    }
}

public struct ConfigurationStore: Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }

    public func load() throws -> Configuration {
        guard FileManager.default.fileExists(atPath: url.path) else { return Configuration() }
        let data = try Data(contentsOf: url)
        let version = try JSONDecoder().decode(Version.self, from: data).schemaVersion
        guard (1...Configuration.currentVersion).contains(version) else {
            throw ConfigurationError.unsupportedVersion(version)
        }
        return try JSONDecoder().decode(Configuration.self, from: data)
    }

    public func save(_ configuration: Configuration) throws {
        var normalized = configuration
        normalized.schemaVersion = Configuration.currentVersion
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(normalized).write(to: url, options: .atomic)
    }

    private struct Version: Decodable { let schemaVersion: Int }
}

public enum RestoreDecision: Equatable, Sendable {
    case restore, alreadyRestored, conflict
    public static func decide(current: [KeyMapping], applied: [KeyMapping], original: [KeyMapping]) -> RestoreDecision {
        if current == original { return .alreadyRestored }
        return current == applied ? .restore : .conflict
    }
}

public enum DisplayArrangementRole: String, Equatable, Sendable {
    case main
    case extended
    case mirrored

    public var title: String {
        switch self {
        case .main: return "主屏"
        case .extended: return "扩展屏"
        case .mirrored: return "镜像屏"
        }
    }
}

public enum DisplayRoleClassifier {
    public static func classify(
        isMain: Bool,
        isPhysicallyMirrored: Bool,
        totalPhysicalDisplayCount: Int
    ) -> DisplayArrangementRole {
        if totalPhysicalDisplayCount <= 1 {
            return .main
        }
        if isPhysicallyMirrored {
            return .mirrored
        }
        return isMain ? .main : .extended
    }

    public static func badgeTitle(isBuiltIn: Bool, role: DisplayArrangementRole) -> String {
        let hardware = isBuiltIn ? "内屏" : "外接"
        return "\(hardware) · \(role.title)"
    }

    public static func localizedDisplayName(rawName: String?, isBuiltIn: Bool, displayID: UInt32) -> String {
        let trimmed = rawName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isBuiltIn {
            if trimmed.isEmpty
                || trimmed.caseInsensitiveCompare("Built-in Display") == .orderedSame
                || trimmed.caseInsensitiveCompare("Color LCD") == .orderedSame
                || trimmed.caseInsensitiveCompare("Colour LCD") == .orderedSame {
                return "内建显示屏"
            }
            if trimmed.caseInsensitiveCompare("Built-in Retina Display") == .orderedSame {
                return "内建视网膜显示屏"
            }
            return trimmed
        }
        return trimmed.isEmpty ? "外接显示器 #\(displayID)" : trimmed
    }
}
