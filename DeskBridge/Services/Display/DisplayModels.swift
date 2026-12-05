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
    var id: String { String(format: "%.2f", refreshRate) }
    let refreshRate: Double
    let label: String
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
    let physicalSizeMM: CGSize
    let isCurrentlyHiDPI: Bool
    let canSoftReconnect: Bool
    var brightnessMode: BrightnessControlMode
    var brightness: Double
    var supportsDDCContrast: Bool
    var ddcContrast: Double
    let refreshOptions: [DisplayRefreshOption]
    let hiDPIEvaluation: HiDPIEvaluation
    let overrideStatus: DisplayOverrideStatus
    var colorAdjustEnabled: Bool
    var colorTemperatureKelvin: Double
    var gammaAdjust: Double

    /// 原地开启 HiDPI 时的目标逻辑分辨率（保持用户当前分辨率不变；若异常越界则回退物理原生分辨率）
    var inPlaceTargetWidth: Int {
        (logicalWidth >= 1280 && logicalWidth <= nativePixelWidth) ? logicalWidth : nativePixelWidth
    }

    var inPlaceTargetHeight: Int {
        (logicalHeight >= 720 && logicalHeight <= nativePixelHeight) ? logicalHeight : nativePixelHeight
    }

    var inPlaceTargetSummary: String {
        "\(inPlaceTargetWidth) × \(inPlaceTargetHeight)"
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
