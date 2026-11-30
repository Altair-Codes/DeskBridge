import Foundation

public enum NativeHiDPIStatus: Equatable, Sendable {
    /// 显示器当前已经运行在原生 HiDPI 模式下，无需开启虚拟屏。
    case alreadyActive
    /// 当前为 LoDPI，但系统模式列表中已有原生 HiDPI 档位，可直接切换。
    case nativeAvailable
    /// 显示器本身不具备原生 HiDPI 模式，需通过虚拟屏实时镜像开启。
    case unsupported
}

public struct DisplayModeDescriptor: Equatable, Hashable, Sendable {
    public let logicalWidth: Int
    public let logicalHeight: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double

    public var isNativeHiDPI: Bool {
        pixelWidth > logicalWidth && pixelHeight > logicalHeight
    }

    public init(logicalWidth: Int, logicalHeight: Int, pixelWidth: Int, pixelHeight: Int, refreshRate: Double) {
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
    }
}

public enum HiDPIStrategy: Equatable, Hashable, Sendable {
    case nativeMode
    case virtualMirror
}

public struct HiDPIPreset: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(logicalWidth)x\(logicalHeight)-\(strategy == .nativeMode ? "n" : "v")" }
    public let logicalWidth: Int
    public let logicalHeight: Int
    public let backingWidth: Int
    public let backingHeight: Int
    public let scaleFactor: Int
    public let strategy: HiDPIStrategy
    public let label: String

    public init(
        logicalWidth: Int,
        logicalHeight: Int,
        backingWidth: Int,
        backingHeight: Int,
        scaleFactor: Int,
        strategy: HiDPIStrategy,
        label: String
    ) {
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.backingWidth = backingWidth
        self.backingHeight = backingHeight
        self.scaleFactor = scaleFactor
        self.strategy = strategy
        self.label = label
    }
}

public struct HiDPIEvaluation: Equatable, Sendable {
    public let status: NativeHiDPIStatus
    public let presets: [HiDPIPreset]
    public let needsVirtualDisplay: Bool

    public init(status: NativeHiDPIStatus, presets: [HiDPIPreset], needsVirtualDisplay: Bool) {
        self.status = status
        self.presets = presets
        self.needsVirtualDisplay = needsVirtualDisplay
    }
}

public enum HiDPICalculator {
    private static let maxBackingWidth = 7680
    private static let maxBackingHeight = 4320
    private static let minLogicalWidth = 1024
    private static let minLogicalHeight = 600

    public static func evaluate(
        nativePixelWidth: Int,
        nativePixelHeight: Int,
        currentMode: DisplayModeDescriptor,
        availableModes: [DisplayModeDescriptor],
        isBuiltIn: Bool
    ) -> HiDPIEvaluation {
        let nativePresets = extractNativeHiDPIPresets(
            nativePixelWidth: nativePixelWidth,
            nativePixelHeight: nativePixelHeight,
            availableModes: availableModes
        )

        // 若显示器本身已处于原生 HiDPI 或为内建 Retina 屏，绝不生成虚拟屏选项。
        if isBuiltIn || currentMode.isNativeHiDPI {
            return HiDPIEvaluation(
                status: .alreadyActive,
                presets: nativePresets,
                needsVirtualDisplay: false
            )
        }

        // 若系统模式中已经具备原生 HiDPI 模式，优先直切原生模式，不建虚拟屏。
        if !nativePresets.isEmpty {
            return HiDPIEvaluation(
                status: .nativeAvailable,
                presets: nativePresets,
                needsVirtualDisplay: false
            )
        }

        // 否则针对不支持原生 HiDPI 的显示器（1K/2K/宽屏等）生成 2× 虚拟屏档位。
        let virtualPresets = generateVirtualPresets(
            nativePixelWidth: nativePixelWidth,
            nativePixelHeight: nativePixelHeight
        )
        return HiDPIEvaluation(
            status: .unsupported,
            presets: virtualPresets,
            needsVirtualDisplay: true
        )
    }

    private static func extractNativeHiDPIPresets(
        nativePixelWidth: Int,
        nativePixelHeight: Int,
        availableModes: [DisplayModeDescriptor]
    ) -> [HiDPIPreset] {
        guard nativePixelWidth > 0, nativePixelHeight > 0 else { return [] }
        let targetAspect = Double(nativePixelWidth) / Double(nativePixelHeight)
        var bestByLogical: [String: DisplayModeDescriptor] = [:]

        for mode in availableModes where mode.isNativeHiDPI {
            guard mode.logicalWidth >= minLogicalWidth, mode.logicalHeight >= minLogicalHeight else { continue }
            let aspect = Double(mode.logicalWidth) / Double(mode.logicalHeight)
            guard abs(aspect - targetAspect) / targetAspect <= 0.025 else { continue }
            let key = "\(mode.logicalWidth)x\(mode.logicalHeight)"
            if let existing = bestByLogical[key] {
                if mode.pixelWidth > existing.pixelWidth || mode.refreshRate > existing.refreshRate {
                    bestByLogical[key] = mode
                }
            } else {
                bestByLogical[key] = mode
            }
        }

        return bestByLogical.values
            .sorted { $0.logicalWidth == $1.logicalWidth ? $0.logicalHeight > $1.logicalHeight : $0.logicalWidth > $1.logicalWidth }
            .map { mode in
                HiDPIPreset(
                    logicalWidth: mode.logicalWidth,
                    logicalHeight: mode.logicalHeight,
                    backingWidth: mode.pixelWidth,
                    backingHeight: mode.pixelHeight,
                    scaleFactor: max(2, mode.pixelWidth / max(1, mode.logicalWidth)),
                    strategy: .nativeMode,
                    label: "\(mode.logicalWidth) × \(mode.logicalHeight)（原生 HiDPI）"
                )
            }
    }

    private static func generateVirtualPresets(nativePixelWidth: Int, nativePixelHeight: Int) -> [HiDPIPreset] {
        guard nativePixelWidth >= minLogicalWidth, nativePixelHeight >= minLogicalHeight else { return [] }
        let aspect = Double(nativePixelWidth) / Double(nativePixelHeight)
        var candidates: [(Int, Int)] = []

        if abs(aspect - (16.0 / 9.0)) <= 0.03 {
            if nativePixelWidth == 1920 && nativePixelHeight == 1080 {
                candidates = [(1920, 1080), (1600, 900), (1440, 810), (1280, 720)]
            } else if nativePixelWidth == 2560 && nativePixelHeight == 1440 {
                candidates = [(2560, 1440), (2048, 1152), (1920, 1080), (1600, 900)]
            }
        }

        if candidates.isEmpty {
            let scales: [Double] = [1.0, 0.85, 0.75, 0.667, 0.5]
            for scale in scales {
                let w = alignEven(Int((Double(nativePixelWidth) * scale).rounded()))
                let h = alignEven(Int((Double(nativePixelHeight) * scale).rounded()))
                candidates.append((w, h))
            }
        }

        var seen = Set<String>()
        var result: [HiDPIPreset] = []
        for (w, h) in candidates {
            let evenW = alignEven(w)
            let evenH = alignEven(h)
            let bw = evenW * 2
            let bh = evenH * 2
            guard evenW >= minLogicalWidth,
                  evenH >= minLogicalHeight,
                  bw <= maxBackingWidth,
                  bh <= maxBackingHeight else {
                continue
            }
            let key = "\(evenW)x\(evenH)"
            guard seen.insert(key).inserted else { continue }
            let suffix = (evenW == nativePixelWidth && evenH == nativePixelHeight) ? "原生比例 2×" : "缩放 2×"
            result.append(
                HiDPIPreset(
                    logicalWidth: evenW,
                    logicalHeight: evenH,
                    backingWidth: bw,
                    backingHeight: bh,
                    scaleFactor: 2,
                    strategy: .virtualMirror,
                    label: "\(evenW) × \(evenH)（\(suffix)）"
                )
            )
        }
        return result.sorted { $0.logicalWidth > $1.logicalWidth }
    }

    private static func alignEven(_ value: Int) -> Int {
        (value / 2) * 2
    }
}
