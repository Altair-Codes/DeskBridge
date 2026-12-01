import Foundation

public enum NativeHiDPIStatus: Equatable, Sendable {
    /// 内建 Retina 屏幕，系统原生 HiDPI。
    case builtInRetina
    /// 外接屏当前已经运行在实用的原生 HiDPI 模式下（非过小半倍档位）。
    case usableNativeActive
    /// 外接屏当前处于 LoDPI，但系统模式中已有实用的原生 HiDPI 档位可直接切换。
    case usableNativeAvailable
    /// 仅有 LoDPI 或仅自带过小的半倍 HiDPI（例如 2K 屏只有 1280×720），需要注入系统原生 HiDPI 配置。
    case needsOverrideInjection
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

public struct HiDPIPreset: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(logicalWidth)x\(logicalHeight)" }
    public let logicalWidth: Int
    public let logicalHeight: Int
    public let backingWidth: Int
    public let backingHeight: Int
    public let scaleFactor: Int
    public let isNativeResolutionMatch: Bool
    public let label: String

    public init(
        logicalWidth: Int,
        logicalHeight: Int,
        backingWidth: Int,
        backingHeight: Int,
        scaleFactor: Int,
        isNativeResolutionMatch: Bool,
        label: String
    ) {
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.backingWidth = backingWidth
        self.backingHeight = backingHeight
        self.scaleFactor = scaleFactor
        self.isNativeResolutionMatch = isNativeResolutionMatch
        self.label = label
    }
}

public struct HiDPIEvaluation: Equatable, Sendable {
    public let status: NativeHiDPIStatus
    public let usableNativePresets: [HiDPIPreset]
    public let synthesizedHiDPIPresets: [HiDPIPreset]
    public let recommendedOverrideResolutions: [CustomLogicalResolution]
    public let needsOverrideInjection: Bool

    /// 当前显示器可直接点击切换的 2× HiDPI 档位列表（原生可用时优先用原生，2K/1080p/带鱼屏自动提供硬件加速 2× 档位）。
    public var displayablePresets: [HiDPIPreset] {
        usableNativePresets.isEmpty ? synthesizedHiDPIPresets : usableNativePresets
    }

    public init(
        status: NativeHiDPIStatus,
        usableNativePresets: [HiDPIPreset],
        synthesizedHiDPIPresets: [HiDPIPreset] = [],
        recommendedOverrideResolutions: [CustomLogicalResolution],
        needsOverrideInjection: Bool
    ) {
        self.status = status
        self.usableNativePresets = usableNativePresets
        self.synthesizedHiDPIPresets = synthesizedHiDPIPresets
        self.recommendedOverrideResolutions = recommendedOverrideResolutions
        self.needsOverrideInjection = needsOverrideInjection
    }
}

public enum HiDPICalculator {
    private static let maxBackingWidth = 7680
    private static let maxBackingHeight = 4320
    private static let minLogicalWidth = 1280
    private static let minLogicalHeight = 720

    public static func evaluate(
        nativePixelWidth: Int,
        nativePixelHeight: Int,
        currentMode: DisplayModeDescriptor,
        availableModes: [DisplayModeDescriptor],
        isBuiltIn: Bool,
        customResolutions: [CustomLogicalResolution] = []
    ) -> HiDPIEvaluation {
        let usablePresets = extractUsableNativeHiDPIPresets(
            nativePixelWidth: nativePixelWidth,
            nativePixelHeight: nativePixelHeight,
            availableModes: availableModes,
            isBuiltIn: isBuiltIn
        )
        let overrideResolutions = recommendedOverrideResolutions(
            nativePixelWidth: nativePixelWidth,
            nativePixelHeight: nativePixelHeight,
            customResolutions: customResolutions
        )
        let synthesizedPresets = overrideResolutions.map { item in
            let isNativeMatch = (item.width == nativePixelWidth && item.height == nativePixelHeight)
            return HiDPIPreset(
                logicalWidth: item.width,
                logicalHeight: item.height,
                backingWidth: item.width * 2,
                backingHeight: item.height * 2,
                scaleFactor: 2,
                isNativeResolutionMatch: isNativeMatch,
                label: isNativeMatch
                    ? "\(item.width) × \(item.height)（原分辨率 2× HiDPI）"
                    : "\(item.width) × \(item.height)（2× HiDPI）"
            )
        }

        if isBuiltIn {
            return HiDPIEvaluation(
                status: .builtInRetina,
                usableNativePresets: usablePresets,
                synthesizedHiDPIPresets: [],
                recommendedOverrideResolutions: [],
                needsOverrideInjection: false
            )
        }

        if isUsableNativeHiDPI(mode: currentMode, nativePixelWidth: nativePixelWidth, nativePixelHeight: nativePixelHeight, isBuiltIn: false) {
            return HiDPIEvaluation(
                status: .usableNativeActive,
                usableNativePresets: usablePresets,
                synthesizedHiDPIPresets: synthesizedPresets,
                recommendedOverrideResolutions: overrideResolutions,
                needsOverrideInjection: false
            )
        }

        if !usablePresets.isEmpty {
            return HiDPIEvaluation(
                status: .usableNativeAvailable,
                usableNativePresets: usablePresets,
                synthesizedHiDPIPresets: synthesizedPresets,
                recommendedOverrideResolutions: overrideResolutions,
                needsOverrideInjection: false
            )
        }

        return HiDPIEvaluation(
            status: .needsOverrideInjection,
            usableNativePresets: [],
            synthesizedHiDPIPresets: synthesizedPresets,
            recommendedOverrideResolutions: overrideResolutions,
            needsOverrideInjection: true
        )
    }

    /// 判断某模式是否为“实用原生 HiDPI”：
    /// 排除 2K/1K 屏自带的“物理像素简单 ÷2”半倍档位（例如 2560×1440 屏上的 1280×720），
    /// 仅认可：内建 Retina、超采样缓冲（backing > native）或 4K+ 屏的标准 HiDPI。
    public static func isUsableNativeHiDPI(
        mode: DisplayModeDescriptor,
        nativePixelWidth: Int,
        nativePixelHeight: Int,
        isBuiltIn: Bool
    ) -> Bool {
        guard mode.isNativeHiDPI else { return false }
        if isBuiltIn { return true }

        // 真正的高分 4K/5K/6K 显示器（原生 ≥ 3840），其 1920×1080 及以上原生 HiDPI 是完全可用的
        if nativePixelWidth >= 3840 && mode.logicalWidth >= 1920 {
            return true
        }

        // 对于 2K/1K/带鱼屏：只有系统具备高于物理面板的 2× 渲染缓冲（如 2560×1440 -> 5120×2880），
        // 或逻辑宽度明显高于半分辨率（> native/2），才是真正可用的 HiDPI，过滤掉 1280×720 这种半倍大果粒档位。
        return mode.pixelWidth > nativePixelWidth || mode.pixelHeight > nativePixelHeight || mode.logicalWidth > (nativePixelWidth / 2)
    }

    public static func recommendedOverrideResolutions(
        nativePixelWidth: Int,
        nativePixelHeight: Int,
        customResolutions: [CustomLogicalResolution] = []
    ) -> [CustomLogicalResolution] {
        guard nativePixelWidth >= minLogicalWidth, nativePixelHeight >= minLogicalHeight else { return [] }
        let aspect = Double(nativePixelWidth) / Double(nativePixelHeight)
        var candidates: [CustomLogicalResolution] = []

        if abs(aspect - (16.0 / 9.0)) <= 0.03 {
            if nativePixelWidth == 2560 && nativePixelHeight == 1440 {
                candidates = [
                    CustomLogicalResolution(width: 2560, height: 1440),
                    CustomLogicalResolution(width: 2048, height: 1152),
                    CustomLogicalResolution(width: 1920, height: 1080),
                    CustomLogicalResolution(width: 1600, height: 900)
                ]
            } else if nativePixelWidth == 1920 && nativePixelHeight == 1080 {
                candidates = [
                    CustomLogicalResolution(width: 1920, height: 1080),
                    CustomLogicalResolution(width: 1600, height: 900),
                    CustomLogicalResolution(width: 1440, height: 810)
                ]
            }
        }

        if candidates.isEmpty {
            let scales: [Double] = [1.0, 0.85, 0.75]
            for scale in scales {
                let w = alignEven(Int((Double(nativePixelWidth) * scale).rounded()))
                let h = alignEven(Int((Double(nativePixelHeight) * scale).rounded()))
                candidates.append(CustomLogicalResolution(width: w, height: h))
            }
        }

        candidates.append(contentsOf: customResolutions)

        var seen = Set<String>()
        var result: [CustomLogicalResolution] = []
        for item in candidates {
            let w = alignEven(item.width)
            let h = alignEven(item.height)
            guard w >= minLogicalWidth,
                  h >= minLogicalHeight,
                  w * 2 <= maxBackingWidth,
                  h * 2 <= maxBackingHeight else {
                continue
            }
            let normalized = CustomLogicalResolution(width: w, height: h)
            guard seen.insert(normalized.id).inserted else { continue }
            result.append(normalized)
        }

        return result.sorted {
            let lhsNative = ($0.width == nativePixelWidth && $0.height == nativePixelHeight)
            let rhsNative = ($1.width == nativePixelWidth && $1.height == nativePixelHeight)
            if lhsNative != rhsNative { return lhsNative }
            if $0.width != $1.width { return $0.width > $1.width }
            return $0.height > $1.height
        }
    }

    private static func extractUsableNativeHiDPIPresets(
        nativePixelWidth: Int,
        nativePixelHeight: Int,
        availableModes: [DisplayModeDescriptor],
        isBuiltIn: Bool
    ) -> [HiDPIPreset] {
        guard nativePixelWidth > 0, nativePixelHeight > 0 else { return [] }
        let targetAspect = Double(nativePixelWidth) / Double(nativePixelHeight)
        var bestByLogical: [String: DisplayModeDescriptor] = [:]

        for mode in availableModes where isUsableNativeHiDPI(
            mode: mode,
            nativePixelWidth: nativePixelWidth,
            nativePixelHeight: nativePixelHeight,
            isBuiltIn: isBuiltIn
        ) {
            guard mode.logicalWidth >= minLogicalWidth, mode.logicalHeight >= minLogicalHeight else { continue }
            let aspect = Double(mode.logicalWidth) / Double(mode.logicalHeight)
            guard abs(aspect - targetAspect) / targetAspect <= 0.03 else { continue }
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
            .sorted {
                let lhsNative = ($0.logicalWidth == nativePixelWidth && $0.logicalHeight == nativePixelHeight)
                let rhsNative = ($1.logicalWidth == nativePixelWidth && $1.logicalHeight == nativePixelHeight)
                if lhsNative != rhsNative { return lhsNative }
                return $0.logicalWidth == $1.logicalWidth ? $0.logicalHeight > $1.logicalHeight : $0.logicalWidth > $1.logicalWidth
            }
            .map { mode in
                let isNativeMatch = (mode.logicalWidth == nativePixelWidth && mode.logicalHeight == nativePixelHeight)
                return HiDPIPreset(
                    logicalWidth: mode.logicalWidth,
                    logicalHeight: mode.logicalHeight,
                    backingWidth: mode.pixelWidth,
                    backingHeight: mode.pixelHeight,
                    scaleFactor: max(2, mode.pixelWidth / max(1, mode.logicalWidth)),
                    isNativeResolutionMatch: isNativeMatch,
                    label: isNativeMatch
                        ? "\(mode.logicalWidth) × \(mode.logicalHeight)（原分辨率 HiDPI）"
                        : "\(mode.logicalWidth) × \(mode.logicalHeight)（原生 HiDPI）"
                )
            }
    }

    private static func alignEven(_ value: Int) -> Int {
        (value / 2) * 2
    }
}
