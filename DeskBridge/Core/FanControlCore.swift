import Foundation

/// 本机温控与风扇硬件支持能力分类。
public enum MacThermalCapability: Equatable, Sendable {
    case supported(fanCount: Int)
    case macBookAirReadOnly(modelDisplay: String)
    case noFansDetected(modelDisplay: String)

    public var isFanControlSupported: Bool {
        if case .supported(let count) = self {
            return count > 0
        }
        return false
    }

    public var isMacBookAir: Bool {
        if case .macBookAirReadOnly = self {
            return true
        }
        return false
    }

    public var modelDisplayName: String {
        switch self {
        case .supported:
            return ""
        case .macBookAirReadOnly(let modelDisplay), .noFansDetected(let modelDisplay):
            return modelDisplay
        }
    }
}

/// 根据机型标识、营销名称及硬件风扇数判断是否支持风扇转速控制。
public enum MacThermalClassifier {
    /// 已知无风扇 Apple Silicon MacBook Air 机型标识符（M2 / M3 / M4 / M5 系列）。
    public static let knownFanlessMacBookAirIdentifiers: Set<String> = [
        "Mac14,2",  // MacBook Air 13" M2
        "Mac14,15", // MacBook Air 15" M2
        "Mac15,12", // MacBook Air 13" M3
        "Mac15,13", // MacBook Air 15" M3
        "Mac16,12", // MacBook Air 13" M4
        "Mac16,13", // MacBook Air 15" M4
        "Mac17,3",  // MacBook Air 13" M5
        "Mac17,4"   // MacBook Air 15" M5
    ]

    public static func classify(
        modelIdentifier: String,
        productName: String?,
        fanCount: Int
    ) -> MacThermalCapability {
        let trimmedIdentifier = modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProduct = productName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let displayModel = trimmedProduct.isEmpty ? (trimmedIdentifier.isEmpty ? "当前 Mac" : trimmedIdentifier) : trimmedProduct

        if isMacBookAir(modelIdentifier: trimmedIdentifier, productName: trimmedProduct) {
            return .macBookAirReadOnly(modelDisplay: displayModel)
        }

        if fanCount <= 0 {
            return .noFansDetected(modelDisplay: displayModel)
        }

        return .supported(fanCount: fanCount)
    }

    public static func isMacBookAir(modelIdentifier: String, productName: String?) -> Bool {
        let normalizedID = modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizedID.lowercased().hasPrefix("macbookair") {
            return true
        }
        if knownFanlessMacBookAirIdentifiers.contains(where: { $0.caseInsensitiveCompare(normalizedID) == .orderedSame }) {
            return true
        }
        if let productName, productName.localizedCaseInsensitiveContains("Air") {
            return true
        }
        return false
    }
}

/// 传感器温控提速曲线类型。
public enum FanCurveProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    /// 渐进护扇曲线（默认）：刚超过起转温度时转速仅微幅上升，温度继续升高后再平滑加速，避免日常轻载转速突跳。
    case progressive
    /// 传统直线线性插值。
    case linear

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .progressive: return "渐进护扇（推荐）"
        case .linear: return "线性提速"
        }
    }

    public var shortTitle: String {
        switch self {
        case .progressive: return "渐进"
        case .linear: return "线性"
        }
    }
}

/// 单个风扇的控制策略。
public enum FanControlMode: Codable, Equatable, Hashable, Sendable {
    case auto
    case constant(rpm: Double)
    case sensorBased(sensorID: String, startTempC: Double, maxTempC: Double, curve: FanCurveProfile = .progressive, stopBelowStart: Bool = true)
    case fullBlast

    private enum CodingKeys: String, CodingKey {
        case kind
        case rpm
        case sensorID
        case startTempC
        case maxTempC
        case curve
        case stopBelowStart
    }

    private enum Kind: String, Codable {
        case auto
        case constant
        case sensorBased
        case fullBlast
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .auto
        switch kind {
        case .auto:
            self = .auto
        case .constant:
            let rpm = try container.decodeIfPresent(Double.self, forKey: .rpm) ?? 2000
            self = .constant(rpm: rpm)
        case .sensorBased:
            let sensorID = try container.decodeIfPresent(String.self, forKey: .sensorID) ?? ThermalSensorID.cpuAverage
            let rawStart = try container.decodeIfPresent(Double.self, forKey: .startTempC) ?? 55
            let rawMax = try container.decodeIfPresent(Double.self, forKey: .maxTempC) ?? 85
            let curve = try container.decodeIfPresent(FanCurveProfile.self, forKey: .curve) ?? .progressive
            let stopBelowStart = try container.decodeIfPresent(Bool.self, forKey: .stopBelowStart) ?? true
            let normalized = FanControlCurveMath.normalizeTempBounds(startTempC: rawStart, maxTempC: rawMax)
            self = .sensorBased(sensorID: sensorID, startTempC: normalized.start, maxTempC: normalized.max, curve: curve, stopBelowStart: stopBelowStart)
        case .fullBlast:
            self = .fullBlast
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .auto:
            try container.encode(Kind.auto, forKey: .kind)
        case .constant(let rpm):
            try container.encode(Kind.constant, forKey: .kind)
            try container.encode(rpm, forKey: .rpm)
        case .sensorBased(let sensorID, let startTempC, let maxTempC, let curve, let stopBelowStart):
            let normalized = FanControlCurveMath.normalizeTempBounds(startTempC: startTempC, maxTempC: maxTempC)
            try container.encode(Kind.sensorBased, forKey: .kind)
            try container.encode(sensorID, forKey: .sensorID)
            try container.encode(normalized.start, forKey: .startTempC)
            try container.encode(normalized.max, forKey: .maxTempC)
            try container.encode(curve, forKey: .curve)
            try container.encode(stopBelowStart, forKey: .stopBelowStart)
        case .fullBlast:
            try container.encode(Kind.fullBlast, forKey: .kind)
        }
    }

    public var isManualOverride: Bool {
        switch self {
        case .auto:
            return false
        case .constant, .sensorBased, .fullBlast:
            return true
        }
    }

    public var shortBadgeTitle: String {
        switch self {
        case .auto:
            return "自动"
        case .constant(let rpm):
            return "恒定 \(Int(rpm.rounded())) RPM"
        case .sensorBased(_, let start, let max, let curve, let stopBelowStart):
            let suffix = stopBelowStart ? " · 低温停转" : ""
            return "温控 \(Int(start.rounded()))–\(Int(max.rounded()))°C · \(curve.shortTitle)\(suffix)"
        case .fullBlast:
            return "全速"
        }
    }
}

/// 常用固定传感器标识常量。
public enum ThermalSensorID {
    public static let cpuAverage = "cpu_avg"
    public static let gpuAverage = "gpu_avg"
}

/// 温度传感器所属类别。
public enum ThermalSensorCategory: String, Codable, CaseIterable, Sendable {
    case wireless
    case battery
    case cpu
    case gpu
    case power
    case enclosure
    case storage
    case other

    public var sectionTitle: String? {
        switch self {
        case .storage:
            return "磁盘驱动器"
        default:
            return nil
        }
    }
}

/// 用户保存的自定义风扇预设。
public struct CustomFanPreset: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var fanModes: [String: FanControlMode]

    public init(id: String = UUID().uuidString, name: String, fanModes: [String: FanControlMode]) {
        self.id = id
        self.name = name
        self.fanModes = fanModes
    }
}

/// 内置温控预设。
public enum BuiltInFanPreset: String, CaseIterable, Identifiable, Sendable {
    case auto
    case quiet
    case balanced
    case cool
    case fullBlast

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "系统自动"
        case .quiet: return "静音护扇（60–92°C）"
        case .balanced: return "智能均衡（55–85°C）"
        case .cool: return "积极散热（48–78°C）"
        case .fullBlast: return "全速运转"
        }
    }

    public var modeTemplate: FanControlMode {
        switch self {
        case .auto:
            return .auto
        case .quiet:
            return .sensorBased(sensorID: ThermalSensorID.cpuAverage, startTempC: 60, maxTempC: 92, curve: .progressive, stopBelowStart: true)
        case .balanced:
            return .sensorBased(sensorID: ThermalSensorID.cpuAverage, startTempC: 55, maxTempC: 85, curve: .progressive, stopBelowStart: true)
        case .cool:
            return .sensorBased(sensorID: ThermalSensorID.cpuAverage, startTempC: 48, maxTempC: 78, curve: .progressive, stopBelowStart: true)
        case .fullBlast:
            return .fullBlast
        }
    }

    public func makeFanModes(
        fanCount: Int,
        defaultSensorID: String = ThermalSensorID.cpuAverage,
        stopBelowStart: Bool = true
    ) -> [String: FanControlMode] {
        guard fanCount > 0 else { return [:] }
        var result: [String: FanControlMode] = [:]
        let mode: FanControlMode
        switch modeTemplate {
        case .sensorBased(_, let start, let max, let curve, _):
            mode = .sensorBased(sensorID: defaultSensorID, startTempC: start, maxTempC: max, curve: curve, stopBelowStart: stopBelowStart)
        default:
            mode = modeTemplate
        }
        for index in 0..<fanCount {
            result[String(index)] = mode
        }
        return result
    }
}

/// 持久化保存到 `configuration.json` 的温控风扇偏好设置。
public struct FanControlPreference: Codable, Equatable, Sendable {
    public static let customPresetSentinelID = "custom"

    public var activePresetID: String
    /// 使用 String 索引（"0"、"1"...）作为键，确保 JSON 编码为对象字典而非数组。
    public var fanModes: [String: FanControlMode]
    public var customPresets: [CustomFanPreset]
    public var restoreAutoOnQuit: Bool
    public var showInMenuBarPopover: Bool
    public var stopFansBelowStartTemp: Bool

    public init(
        activePresetID: String = BuiltInFanPreset.auto.rawValue,
        fanModes: [String: FanControlMode] = [:],
        customPresets: [CustomFanPreset] = [],
        restoreAutoOnQuit: Bool = true,
        showInMenuBarPopover: Bool = true,
        stopFansBelowStartTemp: Bool = true
    ) {
        self.activePresetID = activePresetID
        self.fanModes = fanModes
        self.customPresets = customPresets
        self.restoreAutoOnQuit = restoreAutoOnQuit
        self.showInMenuBarPopover = showInMenuBarPopover
        self.stopFansBelowStartTemp = stopFansBelowStartTemp
    }

    private enum CodingKeys: String, CodingKey {
        case activePresetID
        case fanModes
        case customPresets
        case restoreAutoOnQuit
        case showInMenuBarPopover
        case stopFansBelowStartTemp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        activePresetID = try container.decodeIfPresent(String.self, forKey: .activePresetID) ?? BuiltInFanPreset.auto.rawValue
        fanModes = try container.decodeIfPresent([String: FanControlMode].self, forKey: .fanModes) ?? [:]
        customPresets = try container.decodeIfPresent([CustomFanPreset].self, forKey: .customPresets) ?? []
        restoreAutoOnQuit = try container.decodeIfPresent(Bool.self, forKey: .restoreAutoOnQuit) ?? true
        showInMenuBarPopover = try container.decodeIfPresent(Bool.self, forKey: .showInMenuBarPopover) ?? true
        stopFansBelowStartTemp = try container.decodeIfPresent(Bool.self, forKey: .stopFansBelowStartTemp) ?? true
    }

    public func mode(forFanIndex index: Int) -> FanControlMode {
        fanModes[String(index)] ?? .auto
    }

    public mutating func setMode(_ mode: FanControlMode, forFanIndex index: Int) {
        fanModes[String(index)] = mode
    }

    public func hasAnyActiveManualMode(fanCount: Int) -> Bool {
        if fanCount <= 0 {
            return fanModes.values.contains { $0.isManualOverride }
        }
        return (0..<fanCount).contains { mode(forFanIndex: $0).isManualOverride }
    }
}

/// 温控曲线计算结果。
public struct FanTargetDecision: Equatable, Sendable {
    public let targetRPM: Double?
    public let isSafetyOverride: Bool
    public let isStandbyBelowStart: Bool
    public let safetyReason: String?

    public init(
        targetRPM: Double?,
        isSafetyOverride: Bool = false,
        isStandbyBelowStart: Bool = false,
        safetyReason: String? = nil
    ) {
        self.targetRPM = targetRPM
        self.isSafetyOverride = isSafetyOverride
        self.isStandbyBelowStart = isStandbyBelowStart
        self.safetyReason = safetyReason
    }
}

/// 温控曲线、EMA 温度平滑、写入死区与 SMC 字节编解码工具。
public enum FanControlCurveMath {
    public static let emergencyCoreTempThresholdC: Double = 98.0
    public static let maxSensorFailureTicks: Int = 3
    public static let defaultEMAAlpha: Double = 0.25
    public static let defaultWriteDeadbandRPM: Double = 50.0
    public static let defaultMaxRampUpRPMPerTick: Double = 200.0
    public static let defaultMaxRampDownRPMPerTick: Double = 150.0
    public static let stopHysteresisC: Double = 3.0
    public static let minStartTempC: Double = 25.0
    public static let maxStartTempC: Double = 95.0
    public static let minMaxTempC: Double = 35.0
    public static let maxMaxTempC: Double = 105.0
    public static let minTempSpanC: Double = 5.0

    public static func normalizeTempBounds(startTempC: Double, maxTempC: Double) -> (start: Double, max: Double) {
        let clampedStart = min(max(startTempC.isFinite ? startTempC : 55.0, minStartTempC), maxStartTempC)
        let rawMax = maxTempC.isFinite ? maxTempC : 85.0
        let clampedMax = min(max(rawMax, max(minMaxTempC, clampedStart + minTempSpanC)), maxMaxTempC)
        let finalStart = min(clampedStart, clampedMax - minTempSpanC)
        return (finalStart, clampedMax)
    }

    public static func computeTargetRPM(
        mode: FanControlMode,
        minRPM: Double,
        maxRPM: Double,
        sensorTempC: Double?,
        maxCoreTempC: Double?,
        sensorFailureTicks: Int = 0,
        wasEngaged: Bool = false
    ) -> FanTargetDecision {
        let safeMin = max(0, minRPM.isFinite ? minRPM : 1000)
        let safeMax = max(safeMin, maxRPM.isFinite ? maxRPM : safeMin)

        if !mode.isManualOverride {
            return FanTargetDecision(targetRPM: nil)
        }

        // 任何手动/温控模式下若芯片核心温度达到危险阈值，强制拉满风扇保护硬件
        if let maxCoreTempC, maxCoreTempC.isFinite, maxCoreTempC >= emergencyCoreTempThresholdC {
            return FanTargetDecision(
                targetRPM: safeMax,
                isSafetyOverride: true,
                safetyReason: "核心温度达到 \(Int(maxCoreTempC.rounded()))°C，触发过热全速保护"
            )
        }

        switch mode {
        case .auto:
            return FanTargetDecision(targetRPM: nil)

        case .constant(let rpm):
            let clamped = min(max(rpm.isFinite ? rpm : safeMin, safeMin), safeMax)
            return FanTargetDecision(targetRPM: clamped.rounded())

        case .fullBlast:
            return FanTargetDecision(targetRPM: safeMax.rounded())

        case .sensorBased(_, let startTempC, let maxTempC, let curve, let stopBelowStart):
            guard let temp = sensorTempC, temp.isFinite else {
                if sensorFailureTicks >= maxSensorFailureTicks {
                    return FanTargetDecision(
                        targetRPM: safeMax.rounded(),
                        isSafetyOverride: true,
                        safetyReason: "目标传感器连续失效，已切换至全速保护"
                    )
                }
                if stopBelowStart && !wasEngaged {
                    return FanTargetDecision(targetRPM: nil, isStandbyBelowStart: true)
                }
                return FanTargetDecision(targetRPM: safeMin.rounded())
            }

            let bounds = normalizeTempBounds(startTempC: startTempC, maxTempC: maxTempC)
            if stopBelowStart {
                if !wasEngaged && temp < bounds.start {
                    return FanTargetDecision(targetRPM: nil, isStandbyBelowStart: true)
                }
                if wasEngaged && temp <= bounds.start - stopHysteresisC {
                    return FanTargetDecision(targetRPM: nil, isStandbyBelowStart: true)
                }
            }

            if temp <= bounds.start {
                return FanTargetDecision(targetRPM: safeMin.rounded())
            }
            if temp >= bounds.max {
                return FanTargetDecision(targetRPM: safeMax.rounded())
            }
            let linearT = (temp - bounds.start) / (bounds.max - bounds.start)
            let curvedRatio: Double = {
                switch curve {
                case .progressive:
                    return linearT * linearT
                case .linear:
                    return linearT
                }
            }()
            let rpm = safeMin + curvedRatio * (safeMax - safeMin)
            return FanTargetDecision(targetRPM: min(max(rpm, safeMin), safeMax).rounded())
        }
    }

    /// 限制单次调度周期内的最大升/降速斜率，避免启动或温度波动时转速陡跳损伤风扇电机与轴承。
    public static func stepTowardTargetRPM(
        currentRPM: Double,
        targetRPM: Double,
        minRPM: Double,
        maxRPM: Double,
        isSafetyOverride: Bool,
        maxStepUp: Double = defaultMaxRampUpRPMPerTick,
        maxStepDown: Double = defaultMaxRampDownRPMPerTick
    ) -> Double {
        let safeMin = max(0, minRPM.isFinite ? minRPM : 1000)
        let safeMax = max(safeMin, maxRPM.isFinite ? maxRPM : safeMin)
        let clampedTarget = min(max(targetRPM.isFinite ? targetRPM : safeMin, safeMin), safeMax).rounded()
        if isSafetyOverride {
            return clampedTarget
        }
        let anchor = min(max(currentRPM.isFinite ? currentRPM : safeMin, safeMin), safeMax)
        let delta = clampedTarget - anchor
        if delta > 0 {
            let step = min(delta, max(1, maxStepUp))
            return min(safeMax, (anchor + step).rounded())
        } else if delta < 0 {
            let step = min(-delta, max(1, maxStepDown))
            return max(safeMin, (anchor - step).rounded())
        }
        return clampedTarget
    }

    public static func smoothTemperature(
        previous: Double?,
        current: Double,
        alpha: Double = defaultEMAAlpha
    ) -> Double {
        guard current.isFinite else { return previous ?? 0 }
        guard let previous, previous.isFinite else { return current }
        let clampedAlpha = min(max(alpha, 0.05), 1.0)
        return previous + clampedAlpha * (current - previous)
    }

    public static func shouldCommitRPMWrite(
        targetRPM: Double,
        lastAppliedRPM: Double?,
        minRPM: Double,
        maxRPM: Double,
        deadbandRPM: Double = defaultWriteDeadbandRPM
    ) -> Bool {
        guard let lastAppliedRPM else { return true }
        if abs(targetRPM - minRPM) < 1.0 && abs(lastAppliedRPM - minRPM) >= 1.0 {
            return true
        }
        if abs(targetRPM - maxRPM) < 1.0 && abs(lastAppliedRPM - maxRPM) >= 1.0 {
            return true
        }
        return abs(targetRPM - lastAppliedRPM) >= deadbandRPM
    }

    /// 解析 AppleSMC 常见数值类型。
    public static func parseSMCFloatValue(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0])
                | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16)
                | (UInt32(bytes[3]) << 24)
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil

        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0

        case "sp78":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0

        case "ui8 ":
            guard bytes.count >= 1 else { return nil }
            return Double(bytes[0])

        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1]))

        case "ui32":
            guard bytes.count >= 4 else { return nil }
            let raw = (UInt32(bytes[0]) << 24)
                | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8)
                | UInt32(bytes[3])
            return Double(raw)

        default:
            return nil
        }
    }

    /// 将目标转速编码为 AppleSMC 对应键的字节表示（支持 `flt ` 与 `fpe2`）。
    public static func encodeSMCRPMValue(rpm: Double, type: String) -> [UInt8]? {
        guard rpm.isFinite, rpm >= 0 else { return nil }
        switch type {
        case "flt ":
            let bits = Float(rpm).bitPattern
            return [
                UInt8(bits & 0xff),
                UInt8((bits >> 8) & 0xff),
                UInt8((bits >> 16) & 0xff),
                UInt8((bits >> 24) & 0xff)
            ]

        case "fpe2":
            let scaled = Int((rpm * 4.0).rounded())
            let clamped = UInt16(min(max(scaled, 0), Int(UInt16.max)))
            return [UInt8((clamped >> 8) & 0xff), UInt8(clamped & 0xff)]

        default:
            return nil
        }
    }
}
