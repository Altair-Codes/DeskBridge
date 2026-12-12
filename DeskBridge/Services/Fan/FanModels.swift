import Foundation

struct FanHardwareReading: Equatable, Identifiable, Sendable {
    let index: Int
    let name: String
    let currentRPM: Double
    let minRPM: Double
    let maxRPM: Double
    let targetRPM: Double
    let isHardwareManual: Bool

    var id: Int { index }

    var clampedRatio: Double {
        let span = maxRPM - minRPM
        guard span > 1 else { return 0 }
        return min(max((currentRPM - minRPM) / span, 0), 1)
    }
}

struct TemperatureSensorReading: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let category: ThermalSensorCategory
    let temperatureC: Double
    let isSynthetic: Bool

    var formattedTemperature: String {
        String(format: "%.0f°C", temperatureC.rounded())
    }
}

struct FanLiveStatus: Equatable, Identifiable, Sendable {
    let hardware: FanHardwareReading
    let mode: FanControlMode
    let computedTargetRPM: Double?
    let isStandbyBelowStart: Bool
    let safetyOverrideReason: String?

    var id: Int { hardware.index }
}

enum FanHelperStatus: Equatable, Sendable {
    case notInstalled
    case ready(version: String)
    case needsUpdate(installedVersion: String, bundledVersion: String)
    case unavailableOnThisMac

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var badgeTitle: String {
        switch self {
        case .notInstalled: return "未安装特权助手"
        case .ready(let version): return "助手已就绪 v\(version)"
        case .needsUpdate(let installed, let bundled): return "助手待更新 v\(installed)→v\(bundled)"
        case .unavailableOnThisMac: return "只读监测"
        }
    }
}

struct FanThermalSnapshot: Equatable, Sendable {
    let modelIdentifier: String
    let productName: String
    let capability: MacThermalCapability
    let helperStatus: FanHelperStatus
    let fans: [FanLiveStatus]
    let sensors: [TemperatureSensorReading]
    let cpuAverageC: Double?
    let gpuAverageC: Double?
    let lastUpdatedAt: Date?
    let warningMessage: String?

    static let empty = FanThermalSnapshot(
        modelIdentifier: "",
        productName: "",
        capability: .noFansDetected(modelDisplay: "正在检测"),
        helperStatus: .notInstalled,
        fans: [],
        sensors: [],
        cpuAverageC: nil,
        gpuAverageC: nil,
        lastUpdatedAt: nil,
        warningMessage: nil
    )

    var allSensorsGroupedBySection: [(title: String?, sensors: [TemperatureSensorReading])] {
        let nonStorage = sensors.filter { $0.category != .storage }
        let storage = sensors.filter { $0.category == .storage }
        var sections: [(title: String?, sensors: [TemperatureSensorReading])] = []
        if !nonStorage.isEmpty {
            sections.append((title: nil, sensors: nonStorage))
        }
        if !storage.isEmpty {
            sections.append((title: "磁盘驱动器", sensors: storage))
        }
        return sections
    }
}
