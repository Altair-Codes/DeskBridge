import Foundation

public enum NativeHiDPIStatus: Equatable, Sendable {
    /// 内建 Retina 屏幕，系统原生 HiDPI。
    case builtInRetina
    /// 外接屏当前已经运行在实用的原生 HiDPI 模式下（非过小半倍档位）。
    case usableNativeActive
    /// 外接屏当前处于 LoDPI，但系统/SkyLight 模式表中已有实用的原生 HiDPI 档位可直接切换。
    case usableNativeAvailable
    /// 仅有 LoDPI 或仅自带过小的半倍 HiDPI（例如 2K 屏只有 1280×720），需写入成对 Override 配置解锁。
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
    public let recommendedOverrideResolutions: [CustomLogicalResolution]
    public let needsOverrideInjection: Bool
    /// 当前逻辑分辨率是否已有可直接原地开启的 2× 原生 HiDPI 档位（不改变桌面大小）
    public let hasInPlaceHiDPIForCurrentResolution: Bool
    /// 原生面板物理分辨率（如 2560×1440）是否已有可直接开启的 2× 原生 HiDPI 档位
    public let hasNativeResolutionHiDPIAvailable: Bool

    /// 原分辨率（1:1 视野大小不变）对应的理想 HiDPI 档位；若当前已在其他逻辑分辨率且支持原地 2×，优先匹配当前分辨率
    public func inPlacePreset(currentLogicalWidth: Int, currentLogicalHeight: Int, nativeWidth: Int, nativeHeight: Int) -> HiDPIPreset? {
        if let exactCurrent = usableNativePresets.first(where: {
            $0.logicalWidth == currentLogicalWidth && $0.logicalHeight == currentLogicalHeight
        }) {
            return exactCurrent
        }
        return usableNativePresets.first(where: {
            $0.logicalWidth == nativeWidth && $0.logicalHeight == nativeHeight
        })
    }

    public init(
        status: NativeHiDPIStatus,
        usableNativePresets: [HiDPIPreset],
        recommendedOverrideResolutions: [CustomLogicalResolution],
        needsOverrideInjection: Bool,
        hasInPlaceHiDPIForCurrentResolution: Bool = false,
        hasNativeResolutionHiDPIAvailable: Bool = false
    ) {
        self.status = status
        self.usableNativePresets = usableNativePresets
        self.recommendedOverrideResolutions = recommendedOverrideResolutions
        self.needsOverrideInjection = needsOverrideInjection
        self.hasInPlaceHiDPIForCurrentResolution = hasInPlaceHiDPIForCurrentResolution
        self.hasNativeResolutionHiDPIAvailable = hasNativeResolutionHiDPIAvailable
    }
}

public enum HiDPICalculator {
    /// Apple Silicon / macOS Override 支持最高 8K (7680×4320) 2× 帧缓冲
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

        let hasInPlaceCurrent = usablePresets.contains {
            $0.logicalWidth == currentMode.logicalWidth && $0.logicalHeight == currentMode.logicalHeight
        }
        let hasNativeMatch = usablePresets.contains {
            $0.logicalWidth == nativePixelWidth && $0.logicalHeight == nativePixelHeight
        }

        if isBuiltIn {
            return HiDPIEvaluation(
                status: .builtInRetina,
                usableNativePresets: usablePresets,
                recommendedOverrideResolutions: [],
                needsOverrideInjection: false,
                hasInPlaceHiDPIForCurrentResolution: true,
                hasNativeResolutionHiDPIAvailable: hasNativeMatch
            )
        }

        if isUsableNativeHiDPI(mode: currentMode, nativePixelWidth: nativePixelWidth, nativePixelHeight: nativePixelHeight, isBuiltIn: false) {
            return HiDPIEvaluation(
                status: .usableNativeActive,
                usableNativePresets: usablePresets,
                recommendedOverrideResolutions: overrideResolutions,
                needsOverrideInjection: false,
                hasInPlaceHiDPIForCurrentResolution: true,
                hasNativeResolutionHiDPIAvailable: hasNativeMatch
            )
        }

        if !usablePresets.isEmpty {
            return HiDPIEvaluation(
                status: .usableNativeAvailable,
                usableNativePresets: usablePresets,
                recommendedOverrideResolutions: overrideResolutions,
                needsOverrideInjection: false,
                hasInPlaceHiDPIForCurrentResolution: hasInPlaceCurrent,
                hasNativeResolutionHiDPIAvailable: hasNativeMatch
            )
        }

        return HiDPIEvaluation(
            status: .needsOverrideInjection,
            usableNativePresets: [],
            recommendedOverrideResolutions: overrideResolutions,
            needsOverrideInjection: true,
            hasInPlaceHiDPIForCurrentResolution: false,
            hasNativeResolutionHiDPIAvailable: false
        )
    }

    public static func isUsableNativeHiDPI(
        mode: DisplayModeDescriptor,
        nativePixelWidth: Int,
        nativePixelHeight: Int,
        isBuiltIn: Bool
    ) -> Bool {
        guard mode.isNativeHiDPI else { return false }
        if isBuiltIn { return true }

        if nativePixelWidth >= 3840 && mode.logicalWidth >= 1920 {
            return true
        }

        return mode.pixelWidth > nativePixelWidth
            || mode.pixelHeight > nativePixelHeight
            || mode.logicalWidth > (nativePixelWidth / 2)
    }

    public static func recommendedOverrideResolutions(
        nativePixelWidth: Int,
        nativePixelHeight: Int,
        customResolutions: [CustomLogicalResolution] = []
    ) -> [CustomLogicalResolution] {
        guard nativePixelWidth >= minLogicalWidth, nativePixelHeight >= minLogicalHeight else { return [] }
        let aspect = Double(nativePixelWidth) / Double(nativePixelHeight)
        var candidates: [CustomLogicalResolution] = []

        // 始终置顶原分辨率（2560×1440 / 1920×1080 / 3440×1440 等）及紧邻的准原生档位（兼容 16:10 面板纵向管道边界）
        candidates.append(CustomLogicalResolution(width: nativePixelWidth, height: nativePixelHeight))

        let nearNativeW = alignEven(Int((Double(nativePixelWidth) * 0.9875).rounded()))
        let nearNativeH = alignEven(Int((Double(nativePixelHeight) * 0.9875).rounded()))
        if nearNativeW < nativePixelWidth, nearNativeH < nativePixelHeight {
            candidates.append(CustomLogicalResolution(width: nearNativeW, height: nearNativeH))
        }

        if abs(aspect - (16.0 / 9.0)) <= 0.03 {
            if nativePixelWidth == 2560 && nativePixelHeight == 1440 {
                candidates.append(contentsOf: [
                    CustomLogicalResolution(width: 2304, height: 1296),
                    CustomLogicalResolution(width: 2048, height: 1152),
                    CustomLogicalResolution(width: 1920, height: 1080),
                    CustomLogicalResolution(width: 1600, height: 900)
                ])
            } else if nativePixelWidth == 1920 && nativePixelHeight == 1080 {
                candidates.append(contentsOf: [
                    CustomLogicalResolution(width: 1600, height: 900),
                    CustomLogicalResolution(width: 1440, height: 810)
                ])
            }
        }

        if candidates.count <= 2 {
            let scales: [Double] = [0.90, 0.85, 0.75]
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
                  w <= nativePixelWidth,
                  h <= nativePixelHeight,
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
            guard mode.logicalWidth >= minLogicalWidth,
                  mode.logicalHeight >= minLogicalHeight,
                  mode.logicalWidth <= nativePixelWidth,
                  mode.logicalHeight <= nativePixelHeight else {
                continue
            }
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
                        ? "\(mode.logicalWidth) × \(mode.logicalHeight)（原分辨率原生 HiDPI）"
                        : "\(mode.logicalWidth) × \(mode.logicalHeight)（原生 HiDPI）"
                )
            }
    }

    private static func alignEven(_ value: Int) -> Int {
        (value / 2) * 2
    }
}

public enum EDIDParser {
    /// 从标准 128+ 字节 EDID 的首个 Detailed Timing Descriptor（偏移 54）解析面板物理原生像素尺寸。
    public static func preferredNativePixels(from edid: Data) -> (width: Int, height: Int)? {
        guard edid.count >= 128 else { return nil }
        guard edid[0] == 0x00,
              edid[1] == 0xFF,
              edid[2] == 0xFF,
              edid[3] == 0xFF,
              edid[4] == 0xFF,
              edid[5] == 0xFF,
              edid[6] == 0xFF,
              edid[7] == 0x00 else {
            return nil
        }

        let pixelClock = Int(edid[54]) | (Int(edid[55]) << 8)
        guard pixelClock > 0 else { return nil }

        let width = Int(edid[56]) | ((Int(edid[58]) & 0xF0) << 4)
        let height = Int(edid[59]) | ((Int(edid[61]) & 0xF0) << 4)
        guard width >= 640, height >= 480 else { return nil }
        return (width, height)
    }
}
