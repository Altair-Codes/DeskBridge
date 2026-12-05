import CoreGraphics
import Foundation

enum BrightnessControlMode: String, Equatable, Sendable {
    case native
    case combined
    case ddc
    case software

    var badgeTitle: String {
        switch self {
        case .native: return "原生亮度"
        case .combined: return "组合亮度"
        case .ddc: return "DDC 硬件"
        case .software: return "软件调光"
        }
    }

    var supportsCombinedToggle: Bool {
        self == .combined || self == .ddc
    }
}

struct ColorProfileOption: Identifiable, Equatable, Hashable, Sendable {
    var id: String { url.path }
    let name: String
    let url: URL
    let isCurrent: Bool
}

struct DisplayRefreshOption: Identifiable, Equatable, Hashable, Sendable {
    var id: String {
        if let modeNumber {
            return "\(modeNumber)"
        }
        return "\(String(format: "%.2f", refreshRate))-\(isVariable ? 1 : 0)"
    }
    let refreshRate: Double
    let label: String
    let modeNumber: Int32?
    let isVariable: Bool

    init(refreshRate: Double, label: String, modeNumber: Int32? = nil, isVariable: Bool = false) {
        self.refreshRate = refreshRate
        self.label = label
        self.modeNumber = modeNumber
        self.isVariable = isVariable
    }
}

struct DisplayModeItem: Identifiable, Equatable, Hashable, Sendable {
    var id: String {
        "\(logicalWidth)x\(logicalHeight)-\(isHiDPI ? 1 : 0)-\(Int(refreshRate.rounded()))-\(isVariable ? 1 : 0)-\(bitsPerSample)"
    }
    var favoriteKey: String {
        "\(logicalWidth)x\(logicalHeight)-\(isHiDPI ? 1 : 0)"
    }
    let modeNumber: Int32?
    let logicalWidth: Int
    let logicalHeight: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double
    let bitsPerSample: Int
    let isHiDPI: Bool
    let isVariable: Bool
    let isDefault: Bool
    let isNative: Bool
    let isCurrent: Bool
    let refreshTag: String

    var aspectLabel: String {
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        guard logicalWidth > 0, logicalHeight > 0 else { return "" }
        let g = gcd(logicalWidth, logicalHeight)
        let aw = logicalWidth / g
        let ah = logicalHeight / g
        if aw == 8 && ah == 5 { return "16:10" }
        return "\(aw):\(ah)"
    }
}

struct DisplayColorDepthOption: Identifiable, Equatable, Hashable, Sendable {
    var id: Int { bitsPerSample }
    let bitsPerSample: Int
    var label: String { "每样本 \(bitsPerSample) bits" }
}

struct DDCInputSourcePreset: Identifiable, Equatable, Hashable, Sendable {
    var id: UInt16 { value }
    let name: String
    let value: UInt16

    static let defaults: [DDCInputSourcePreset] = [
        DDCInputSourcePreset(name: "DisplayPort 1", value: 0x0F),
        DDCInputSourcePreset(name: "DisplayPort 2", value: 0x10),
        DDCInputSourcePreset(name: "HDMI 1", value: 0x11),
        DDCInputSourcePreset(name: "HDMI 2", value: 0x12),
        DDCInputSourcePreset(name: "HDMI 3", value: 0x13),
        DDCInputSourcePreset(name: "USB-C / TB 1", value: 0x1B),
        DDCInputSourcePreset(name: "USB-C / TB 2", value: 0x19),
        DDCInputSourcePreset(name: "USB-C / TB 3", value: 0x1A),
        DDCInputSourcePreset(name: "USB-C / TB 4", value: 0x1C)
    ]
}

struct DDCAdvancedState: Equatable, Sendable {
    var isLoaded: Bool = false
    var redGain: Double = 0.5
    var greenGain: Double = 0.5
    var blueGain: Double = 0.5
    var redBlackLevel: Double = 0.5
    var greenBlackLevel: Double = 0.5
    var blueBlackLevel: Double = 0.5
    var currentInputSource: UInt16?
}

struct DisplayInfo: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let vendorID: UInt32
    let modelID: UInt32
    let storageKey: String
    let name: String
    let isBuiltIn: Bool
    let isMain: Bool
    let isMirrored: Bool
    let arrangementRole: DisplayArrangementRole
    let nativePixelWidth: Int
    let nativePixelHeight: Int
    let logicalWidth: Int
    let logicalHeight: Int
    let backingPixelWidth: Int
    let backingPixelHeight: Int
    let refreshRate: Double
    let currentIsVariableRefresh: Bool
    let physicalSizeMM: CGSize
    let isCurrentlyHiDPI: Bool
    let canSoftReconnect: Bool
    var brightnessMode: BrightnessControlMode
    var brightness: Double
    var supportsDDCContrast: Bool
    var ddcContrast: Double
    let refreshOptions: [DisplayRefreshOption]
    let modeItems: [DisplayModeItem]
    let colorDepthOptions: [DisplayColorDepthOption]
    let currentBitsPerSample: Int
    let rotationDegrees: Int
    let canRotate: Bool
    let underscanRatio: Double?
    let hiDPIEvaluation: HiDPIEvaluation
    let overrideStatus: DisplayOverrideStatus
    var colorAdjustEnabled: Bool
    var colorTemperatureKelvin: Double
    var gammaAdjust: Double

    /// 当前是否意外落入超过面板原生像素的 1× LoDPI 桌面（例如 2K 屏误切为 5120×2880 @ 1×）
    var isOversizedLoDPI: Bool {
        !isBuiltIn && ModeSwitchVerification.isOversizedLoDPI(
            actualLogicalWidth: logicalWidth,
            actualLogicalHeight: logicalHeight,
            nativePixelWidth: nativePixelWidth,
            nativePixelHeight: nativePixelHeight,
            isHiDPI: isCurrentlyHiDPI
        )
    }

    /// 原地开启 HiDPI 时的目标逻辑分辨率（保持用户当前分辨率不变；若处于超大 LoDPI 或异常越界则回退物理原生分辨率）
    var inPlaceTargetWidth: Int {
        guard !isOversizedLoDPI else { return nativePixelWidth }
        return (logicalWidth >= 1280 && logicalWidth <= nativePixelWidth) ? logicalWidth : nativePixelWidth
    }

    var inPlaceTargetHeight: Int {
        guard !isOversizedLoDPI else { return nativePixelHeight }
        return (logicalHeight >= 720 && logicalHeight <= nativePixelHeight) ? logicalHeight : nativePixelHeight
    }

    var inPlaceTargetSummary: String {
        "\(inPlaceTargetWidth) × \(inPlaceTargetHeight)"
    }

    var backingSummary: String {
        "\(backingPixelWidth) × \(backingPixelHeight)"
    }

    var canRestoreNativeLoDPI: Bool {
        !isBuiltIn && isCurrentlyHiDPI
    }

    var resolutionSummary: String {
        let rateText = refreshRate > 0 ? String(format: " · %.0fHz", refreshRate.rounded()) : ""
        return "\(logicalWidth) × \(logicalHeight)\(rateText)"
    }

    var nativeSummary: String {
        "\(nativePixelWidth) × \(nativePixelHeight)"
    }

    var hardwareTypeLabel: String {
        isBuiltIn ? "内屏" : "外接屏"
    }

    var roleBadgeTitle: String {
        DisplayRoleClassifier.badgeTitle(isBuiltIn: isBuiltIn, role: arrangementRole)
    }
}

struct DisplayModeSnapshot: Equatable, Sendable {
    let displayID: CGDirectDisplayID
    let logicalWidth: Int
    let logicalHeight: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double
    let isHiDPI: Bool
    let skyLightModeNumber: Int32?

    var summary: String {
        let suffix = isHiDPI ? "HiDPI 2×" : "1×"
        let rateText = refreshRate > 0 ? String(format: " @ %.0fHz", refreshRate.rounded()) : ""
        return "\(logicalWidth) × \(logicalHeight)（\(suffix)\(rateText)）"
    }
}

struct HiDPIActivationOutcome: Sendable {
    let displayID: CGDirectDisplayID
    let displayName: String
    let message: String
    let requiresUserConfirmation: Bool
    let appliedDescriptor: DisplayModeDescriptor?
    let previousSnapshot: DisplayModeSnapshot?
}
