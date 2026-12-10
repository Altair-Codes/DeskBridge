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

    /// 忽略 USB/蓝牙重连后可能变化的 LocationID，用于同一物理外接键盘端口漂移自愈。
    public func matchesVendorProduct(_ other: DeviceIdentity) -> Bool {
        vendorID == other.vendorID && productID == other.productID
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

public struct ImageAdjustmentPreference: Codable, Equatable, Sendable {
    public var contrast: Double
    public var gain: Double
    public var gamma: Double
    public var gammaRed: Double
    public var gammaGreen: Double
    public var gammaBlue: Double
    public var gainRed: Double
    public var gainGreen: Double
    public var gainBlue: Double

    public init(
        contrast: Double = 0.0,
        gain: Double = 1.0,
        gamma: Double = 1.0,
        gammaRed: Double = 1.0,
        gammaGreen: Double = 1.0,
        gammaBlue: Double = 1.0,
        gainRed: Double = 1.0,
        gainGreen: Double = 1.0,
        gainBlue: Double = 1.0
    ) {
        self.contrast = contrast
        self.gain = gain
        self.gamma = gamma
        self.gammaRed = gammaRed
        self.gammaGreen = gammaGreen
        self.gammaBlue = gammaBlue
        self.gainRed = gainRed
        self.gainGreen = gainGreen
        self.gainBlue = gainBlue
    }

    public var isNeutral: Bool {
        abs(contrast) < 0.005
            && abs(gain - 1.0) < 0.005
            && abs(gamma - 1.0) < 0.005
            && abs(gammaRed - 1.0) < 0.005
            && abs(gammaGreen - 1.0) < 0.005
            && abs(gammaBlue - 1.0) < 0.005
            && abs(gainRed - 1.0) < 0.005
            && abs(gainGreen - 1.0) < 0.005
            && abs(gainBlue - 1.0) < 0.005
    }

    private enum CodingKeys: String, CodingKey {
        case contrast, gain, gamma, gammaRed, gammaGreen, gammaBlue, gainRed, gainGreen, gainBlue
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0.0
        gain = try c.decodeIfPresent(Double.self, forKey: .gain) ?? 1.0
        gamma = try c.decodeIfPresent(Double.self, forKey: .gamma) ?? 1.0
        gammaRed = try c.decodeIfPresent(Double.self, forKey: .gammaRed) ?? 1.0
        gammaGreen = try c.decodeIfPresent(Double.self, forKey: .gammaGreen) ?? 1.0
        gammaBlue = try c.decodeIfPresent(Double.self, forKey: .gammaBlue) ?? 1.0
        gainRed = try c.decodeIfPresent(Double.self, forKey: .gainRed) ?? 1.0
        gainGreen = try c.decodeIfPresent(Double.self, forKey: .gainGreen) ?? 1.0
        gainBlue = try c.decodeIfPresent(Double.self, forKey: .gainBlue) ?? 1.0
    }
}

public struct EyeCareSchedulePreference: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var scheduleEnabled: Bool
    public var startHour: Int
    public var startMinute: Int
    public var endHour: Int
    public var endMinute: Int
    public var transitionMinutes: Int
    public var targetKelvin: Double
    public var blueLightSoftening: Double

    public init(
        enabled: Bool = false,
        scheduleEnabled: Bool = false,
        startHour: Int = 21,
        startMinute: Int = 0,
        endHour: Int = 7,
        endMinute: Int = 0,
        transitionMinutes: Int = 30,
        targetKelvin: Double = 3800,
        blueLightSoftening: Double = 0.15
    ) {
        self.enabled = enabled
        self.scheduleEnabled = scheduleEnabled
        self.startHour = startHour
        self.startMinute = startMinute
        self.endHour = endHour
        self.endMinute = endMinute
        self.transitionMinutes = transitionMinutes
        self.targetKelvin = targetKelvin
        self.blueLightSoftening = blueLightSoftening
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, scheduleEnabled, startHour, startMinute, endHour, endMinute, transitionMinutes, targetKelvin, blueLightSoftening
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        scheduleEnabled = try c.decodeIfPresent(Bool.self, forKey: .scheduleEnabled) ?? false
        startHour = try c.decodeIfPresent(Int.self, forKey: .startHour) ?? 21
        startMinute = try c.decodeIfPresent(Int.self, forKey: .startMinute) ?? 0
        endHour = try c.decodeIfPresent(Int.self, forKey: .endHour) ?? 7
        endMinute = try c.decodeIfPresent(Int.self, forKey: .endMinute) ?? 0
        transitionMinutes = try c.decodeIfPresent(Int.self, forKey: .transitionMinutes) ?? 30
        targetKelvin = try c.decodeIfPresent(Double.self, forKey: .targetKelvin) ?? 3800
        blueLightSoftening = try c.decodeIfPresent(Double.self, forKey: .blueLightSoftening) ?? 0.15
    }
}

public struct SolarLocationPreference: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var cityName: String
    public var latitude: Double
    public var longitude: Double
    public var nightTargetKelvin: Double
    public var autoBrightnessEnabled: Bool
    public var lastAutoLocatedAt: Date?

    public init(
        enabled: Bool = true,
        cityName: String = SolarCityPreset.zhengzhou.name,
        latitude: Double = SolarCityPreset.zhengzhou.latitude,
        longitude: Double = SolarCityPreset.zhengzhou.longitude,
        nightTargetKelvin: Double = 4800,
        autoBrightnessEnabled: Bool = false,
        lastAutoLocatedAt: Date? = nil
    ) {
        self.enabled = enabled
        self.cityName = cityName
        self.latitude = latitude
        self.longitude = longitude
        self.nightTargetKelvin = nightTargetKelvin
        self.autoBrightnessEnabled = autoBrightnessEnabled
        self.lastAutoLocatedAt = lastAutoLocatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, cityName, latitude, longitude, nightTargetKelvin, autoBrightnessEnabled, lastAutoLocatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        cityName = try c.decodeIfPresent(String.self, forKey: .cityName) ?? SolarCityPreset.zhengzhou.name
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude) ?? SolarCityPreset.zhengzhou.latitude
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude) ?? SolarCityPreset.zhengzhou.longitude
        nightTargetKelvin = try c.decodeIfPresent(Double.self, forKey: .nightTargetKelvin) ?? 4800
        autoBrightnessEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoBrightnessEnabled) ?? false
        lastAutoLocatedAt = try c.decodeIfPresent(Date.self, forKey: .lastAutoLocatedAt)
    }
}

public struct CameraCalibrationProfile: Codable, Equatable, Sendable {
    public var cameraUniqueID: String
    public var gainR: Double
    public var gainG: Double
    public var gainB: Double
    public var referenceLuma: Double
    public var calibratedAt: Date

    public init(
        cameraUniqueID: String,
        gainR: Double,
        gainG: Double,
        gainB: Double,
        referenceLuma: Double,
        calibratedAt: Date = Date()
    ) {
        self.cameraUniqueID = cameraUniqueID
        self.gainR = min(max(gainR, 0.65), 1.45)
        self.gainG = min(max(gainG, 0.65), 1.45)
        self.gainB = min(max(gainB, 0.65), 1.45)
        self.referenceLuma = min(max(referenceLuma, 0.05), 0.95)
        self.calibratedAt = calibratedAt
    }
}

public enum AmbientSamplingMode: String, Codable, CaseIterable, Equatable, Sendable {
    case adaptiveBackoff
    case manualOrWakeOnly

    public var title: String {
        switch self {
        case .adaptiveBackoff: return "智能退避（仅环境变化时调整）"
        case .manualOrWakeOnly: return "仅手动 / 唤醒时校准"
        }
    }
}

public struct AIAdaptationAnchor: Codable, Equatable, Sendable {
    public var displayStorageKey: String
    public var targetBrightness: Double
    public var targetKelvin: Double
    public var anchorAmbientLuma: Double?
    public var anchorAmbientKelvin: Double?
    public var appliedAt: Date

    public init(
        displayStorageKey: String,
        targetBrightness: Double,
        targetKelvin: Double,
        anchorAmbientLuma: Double?,
        anchorAmbientKelvin: Double?,
        appliedAt: Date = Date()
    ) {
        self.displayStorageKey = displayStorageKey
        self.targetBrightness = targetBrightness
        self.targetKelvin = targetKelvin
        self.anchorAmbientLuma = anchorAmbientLuma
        self.anchorAmbientKelvin = anchorAmbientKelvin
        self.appliedAt = appliedAt
    }
}

public struct AmbientCameraPreference: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var autoBrightnessEnabled: Bool
    public var trueToneEnabled: Bool
    public var sampleIntervalSeconds: Int
    public var preferredCameraUniqueID: String?
    public var brightnessSensitivity: Double
    public var trueToneStrength: Double
    public var samplingMode: AmbientSamplingMode
    public var allowCoolShiftAbove6500K: Bool
    public var calibration: CameraCalibrationProfile?
    public var aiAnchorByDisplay: [String: AIAdaptationAnchor]
    public var manualBrightnessBiasByDisplay: [String: Double]

    public init(
        enabled: Bool = false,
        autoBrightnessEnabled: Bool = true,
        trueToneEnabled: Bool = true,
        sampleIntervalSeconds: Int = 60,
        preferredCameraUniqueID: String? = nil,
        brightnessSensitivity: Double = 1.0,
        trueToneStrength: Double = 0.65,
        samplingMode: AmbientSamplingMode = .adaptiveBackoff,
        allowCoolShiftAbove6500K: Bool = false,
        calibration: CameraCalibrationProfile? = nil,
        aiAnchorByDisplay: [String: AIAdaptationAnchor] = [:],
        manualBrightnessBiasByDisplay: [String: Double] = [:]
    ) {
        self.enabled = enabled
        self.autoBrightnessEnabled = autoBrightnessEnabled
        self.trueToneEnabled = trueToneEnabled
        self.sampleIntervalSeconds = sampleIntervalSeconds
        self.preferredCameraUniqueID = preferredCameraUniqueID
        self.brightnessSensitivity = brightnessSensitivity
        self.trueToneStrength = trueToneStrength
        self.samplingMode = samplingMode
        self.allowCoolShiftAbove6500K = allowCoolShiftAbove6500K
        self.calibration = calibration
        self.aiAnchorByDisplay = aiAnchorByDisplay
        self.manualBrightnessBiasByDisplay = manualBrightnessBiasByDisplay
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, autoBrightnessEnabled, trueToneEnabled, sampleIntervalSeconds, preferredCameraUniqueID, brightnessSensitivity, trueToneStrength
        case samplingMode, allowCoolShiftAbove6500K, calibration, aiAnchorByDisplay, manualBrightnessBiasByDisplay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        autoBrightnessEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoBrightnessEnabled) ?? true
        trueToneEnabled = try c.decodeIfPresent(Bool.self, forKey: .trueToneEnabled) ?? true
        sampleIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .sampleIntervalSeconds) ?? 60
        preferredCameraUniqueID = try c.decodeIfPresent(String.self, forKey: .preferredCameraUniqueID)
        brightnessSensitivity = try c.decodeIfPresent(Double.self, forKey: .brightnessSensitivity) ?? 1.0
        trueToneStrength = try c.decodeIfPresent(Double.self, forKey: .trueToneStrength) ?? 0.65
        samplingMode = try c.decodeIfPresent(AmbientSamplingMode.self, forKey: .samplingMode) ?? .adaptiveBackoff
        allowCoolShiftAbove6500K = try c.decodeIfPresent(Bool.self, forKey: .allowCoolShiftAbove6500K) ?? false
        calibration = try c.decodeIfPresent(CameraCalibrationProfile.self, forKey: .calibration)
        aiAnchorByDisplay = try c.decodeIfPresent([String: AIAdaptationAnchor].self, forKey: .aiAnchorByDisplay) ?? [:]
        manualBrightnessBiasByDisplay = try c.decodeIfPresent([String: Double].self, forKey: .manualBrightnessBiasByDisplay) ?? [:]
    }
}

public enum PerAppColorMode: String, Codable, CaseIterable, Equatable, Sendable {
    case colorAccuratePassthrough
    case custom

    public var title: String {
        switch self {
        case .colorAccuratePassthrough: return "色彩准确直通（暂停护眼与原彩）"
        case .custom: return "自定义专属调色"
        }
    }
}

public struct PerAppColorRule: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var bundleID: String
    public var appName: String
    public var enabled: Bool
    public var mode: PerAppColorMode
    public var colorTemperatureKelvin: Double
    public var brightnessOffset: Double
    public var imageAdjustment: ImageAdjustmentPreference
    public var iccProfilePath: String?

    public init(
        id: UUID = UUID(),
        bundleID: String,
        appName: String,
        enabled: Bool = true,
        mode: PerAppColorMode = .colorAccuratePassthrough,
        colorTemperatureKelvin: Double = 6500,
        brightnessOffset: Double = 0.0,
        imageAdjustment: ImageAdjustmentPreference = ImageAdjustmentPreference(),
        iccProfilePath: String? = nil
    ) {
        self.id = id
        self.bundleID = bundleID
        self.appName = appName
        self.enabled = enabled
        self.mode = mode
        self.colorTemperatureKelvin = colorTemperatureKelvin
        self.brightnessOffset = brightnessOffset
        self.imageAdjustment = imageAdjustment
        self.iccProfilePath = iccProfilePath
    }

    private enum CodingKeys: String, CodingKey {
        case id, bundleID, appName, enabled, mode, colorTemperatureKelvin, brightnessOffset, imageAdjustment, iccProfilePath
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        bundleID = try c.decode(String.self, forKey: .bundleID)
        appName = try c.decodeIfPresent(String.self, forKey: .appName) ?? bundleID
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        mode = try c.decodeIfPresent(PerAppColorMode.self, forKey: .mode) ?? .colorAccuratePassthrough
        colorTemperatureKelvin = try c.decodeIfPresent(Double.self, forKey: .colorTemperatureKelvin) ?? 6500
        brightnessOffset = try c.decodeIfPresent(Double.self, forKey: .brightnessOffset) ?? 0.0
        imageAdjustment = try c.decodeIfPresent(ImageAdjustmentPreference.self, forKey: .imageAdjustment) ?? ImageAdjustmentPreference()
        iccProfilePath = try c.decodeIfPresent(String.self, forKey: .iccProfilePath)
    }
}

public struct CustomInputSourceItem: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var vcpValue: UInt16

    public init(id: UUID = UUID(), name: String, vcpValue: UInt16) {
        self.id = id
        self.name = name
        self.vcpValue = vcpValue
    }
}

public struct MiniMaxPreference: Codable, Equatable, Sendable {
    public static let defaultBaseURL = "https://api.minimax.chat/v1/chat/completions"
    public static let defaultModelName = "MiniMax-M4"

    public var enabled: Bool
    public var baseURL: String
    public var modelName: String

    public init(
        enabled: Bool = false,
        baseURL: String = MiniMaxPreference.defaultBaseURL,
        modelName: String = MiniMaxPreference.defaultModelName
    ) {
        self.enabled = enabled
        self.baseURL = baseURL
        self.modelName = modelName
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, baseURL, modelName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let rawURL = try c.decodeIfPresent(String.self, forKey: .baseURL)?.trimmingCharacters(in: .whitespacesAndNewlines)
        baseURL = (rawURL?.isEmpty == false ? rawURL! : Self.defaultBaseURL)
        let rawModel = try c.decodeIfPresent(String.self, forKey: .modelName)?.trimmingCharacters(in: .whitespacesAndNewlines)
        modelName = (rawModel?.isEmpty == false ? rawModel! : Self.defaultModelName)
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
    public var imageAdjustment: ImageAdjustmentPreference
    public var favoriteModeKeys: [String]
    public var customInputSources: [CustomInputSourceItem]

    public init(
        softwareBrightness: Double = 1.0,
        colorTemperatureKelvin: Double = 6500,
        gammaAdjust: Double = 1.0,
        colorAdjustEnabled: Bool = false,
        hiDPIEnabled: Bool = false,
        preferredHiDPIWidth: Int? = nil,
        preferredHiDPIHeight: Int? = nil,
        customHiDPIResolutions: [CustomLogicalResolution] = [],
        combinedBrightnessEnabled: Bool = true,
        imageAdjustment: ImageAdjustmentPreference = ImageAdjustmentPreference(),
        favoriteModeKeys: [String] = [],
        customInputSources: [CustomInputSourceItem] = []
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
        self.imageAdjustment = imageAdjustment
        self.favoriteModeKeys = favoriteModeKeys
        self.customInputSources = customInputSources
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
        case imageAdjustment
        case favoriteModeKeys
        case customInputSources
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
        imageAdjustment = try container.decodeIfPresent(ImageAdjustmentPreference.self, forKey: .imageAdjustment) ?? ImageAdjustmentPreference()
        favoriteModeKeys = try container.decodeIfPresent([String].self, forKey: .favoriteModeKeys) ?? []
        customInputSources = try container.decodeIfPresent([CustomInputSourceItem].self, forKey: .customInputSources) ?? []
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
    public var eyeCare: EyeCareSchedulePreference = EyeCareSchedulePreference()
    public var solarLocation: SolarLocationPreference = SolarLocationPreference()
    public var ambientCamera: AmbientCameraPreference = AmbientCameraPreference()
    public var perAppColorRules: [PerAppColorRule] = []
    public var miniMax: MiniMaxPreference = MiniMaxPreference()
    public var update: UpdatePreference = UpdatePreference()
    public var fanControl: FanControlPreference = FanControlPreference()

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
        case eyeCare
        case solarLocation
        case ambientCamera
        case perAppColorRules
        case miniMax
        case update
        case fanControl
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
        // 兼容旧配置热更新迁移：旧版未写入 singleKeyMappingEnabled 字段时，按 preferredMode == .windows 且已选设备自动继承开启
        let decodedSingleKeyEnabled = try container.decodeIfPresent(Bool.self, forKey: .singleKeyMappingEnabled)
        singleKeyMappingEnabled = decodedSingleKeyEnabled ?? (preferredMode == .windows && selectedDevice != nil)
        shortcutMapping = try container.decodeIfPresent(ShortcutMappingPreference.self, forKey: .shortcutMapping) ?? ShortcutMappingPreference()
        showMenuBarIcon = try container.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? true
        showDockIcon = try container.decodeIfPresent(Bool.self, forKey: .showDockIcon) ?? false
        eyeCare = try container.decodeIfPresent(EyeCareSchedulePreference.self, forKey: .eyeCare) ?? EyeCareSchedulePreference()
        solarLocation = try container.decodeIfPresent(SolarLocationPreference.self, forKey: .solarLocation) ?? SolarLocationPreference()
        ambientCamera = try container.decodeIfPresent(AmbientCameraPreference.self, forKey: .ambientCamera) ?? AmbientCameraPreference()
        perAppColorRules = try container.decodeIfPresent([PerAppColorRule].self, forKey: .perAppColorRules) ?? []
        miniMax = try container.decodeIfPresent(MiniMaxPreference.self, forKey: .miniMax) ?? MiniMaxPreference()
        update = try container.decodeIfPresent(UpdatePreference.self, forKey: .update) ?? UpdatePreference()
        fanControl = try container.decodeIfPresent(FanControlPreference.self, forKey: .fanControl) ?? FanControlPreference()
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
