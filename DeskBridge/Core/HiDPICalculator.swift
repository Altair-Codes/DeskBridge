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

        // 始终置顶面板真实原生像素对应的高分逻辑尺寸（例如 1K→1920×1080@2×，2K→2560×1440@2×，3K→2880×1800/3000×2000@2×）
        candidates.append(CustomLogicalResolution(width: nativePixelWidth, height: nativePixelHeight))

        // 若原生 2× 后端水平像素超过基础款 M 芯片单管线 6144px 极限（如 3440×1440 超宽屏或 4K 屏），补充一档 3072px 安全宽度
        if nativePixelWidth * 2 > 6144 {
            let safeW = alignEven(3072)
            let safeH = alignEven(Int((Double(safeW) / aspect).rounded()))
            if safeW < nativePixelWidth, safeH >= minLogicalHeight {
                candidates.append(CustomLogicalResolution(width: safeW, height: safeH))
            }
        }

        // 精简并按比例通用生成常用缩放档位，避免向 WindowServer 注入过多冗余模式导致匹配偏差或异常选中 1× 过密桌面
        if abs(aspect - (16.0 / 9.0)) <= 0.03 {
            if nativePixelWidth == 2560 && nativePixelHeight == 1440 {
                candidates.append(contentsOf: [
                    CustomLogicalResolution(width: 2048, height: 1152),
                    CustomLogicalResolution(width: 1920, height: 1080)
                ])
            } else if nativePixelWidth == 1920 && nativePixelHeight == 1080 {
                candidates.append(CustomLogicalResolution(width: 1600, height: 900))
            } else {
                appendProportionalResolutions(
                    scales: [0.80, 0.67],
                    nativePixelWidth: nativePixelWidth,
                    nativePixelHeight: nativePixelHeight,
                    into: &candidates
                )
            }
        } else if abs(aspect - (16.0 / 10.0)) <= 0.03 || abs(aspect - 1.5) <= 0.03 {
            // 16:10（2560×1600 / 2880×1800 / 1920×1200）与 3:2（3000×2000 等 3K）
            appendProportionalResolutions(
                scales: [0.85, 0.75],
                nativePixelWidth: nativePixelWidth,
                nativePixelHeight: nativePixelHeight,
                into: &candidates
            )
        } else {
            // 21:9 / 32:9 超宽屏与其他非常规长宽比通用按比例生成
            appendProportionalResolutions(
                scales: [0.85, 0.75],
                nativePixelWidth: nativePixelWidth,
                nativePixelHeight: nativePixelHeight,
                into: &candidates
            )
        }

        // 先规范化自动生成档位并限制默认注入数量上限（<= 4 档），再追加用户显式自定义的档位
        var seen = Set<String>()
        var result: [CustomLogicalResolution] = []

        func appendNormalized(_ items: [CustomLogicalResolution], limit: Int?) {
            for item in items {
                if let limit, result.count >= limit { break }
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
        }

        appendNormalized(candidates, limit: 4)
        appendNormalized(customResolutions, limit: nil)

        return result.sorted {
            let lhsNative = ($0.width == nativePixelWidth && $0.height == nativePixelHeight)
            let rhsNative = ($1.width == nativePixelWidth && $1.height == nativePixelHeight)
            if lhsNative != rhsNative { return lhsNative }
            if $0.width != $1.width { return $0.width > $1.width }
            return $0.height > $1.height
        }
    }

    /// 当 EDID 与 IORegistry 均未取到物理面板像素时，从模式列表推断原生像素尺寸，并排除已注入的 Override 2× 缓冲（防止 2K 屏误判成 5K）。
    public static func resolveNativePixelsFallback(
        modes: [DisplayModeDescriptor],
        overrideBackedLogicalSizes: [CustomLogicalResolution] = [],
        fallbackMode: DisplayModeDescriptor?
    ) -> (width: Int, height: Int) {
        let excludedBackingSizes = Set(
            overrideBackedLogicalSizes.map { "\($0.width * 2)x\($0.height * 2)" }
        )

        let filteredModes = modes.filter { mode in
            !excludedBackingSizes.contains("\(mode.pixelWidth)x\(mode.pixelHeight)")
        }
        let searchPool = filteredModes.isEmpty ? modes : filteredModes

        if let maxOneToOne = searchPool
            .filter({ !$0.isNativeHiDPI && $0.pixelWidth == $0.logicalWidth && $0.pixelHeight == $0.logicalHeight })
            .max(by: { ($0.pixelWidth * $0.pixelHeight) < ($1.pixelWidth * $1.pixelHeight) }) {
            return (maxOneToOne.pixelWidth, maxOneToOne.pixelHeight)
        }

        if let maxPixelMode = searchPool.max(by: { ($0.pixelWidth * $0.pixelHeight) < ($1.pixelWidth * $1.pixelHeight) }) {
            return (maxPixelMode.pixelWidth, maxPixelMode.pixelHeight)
        }

        if let fallbackMode {
            let fallbackKey = "\(fallbackMode.pixelWidth)x\(fallbackMode.pixelHeight)"
            if !excludedBackingSizes.contains(fallbackKey) {
                return (max(1, fallbackMode.pixelWidth), max(1, fallbackMode.pixelHeight))
            }
            if !fallbackMode.isNativeHiDPI && excludedBackingSizes.contains("\(fallbackMode.logicalWidth)x\(fallbackMode.logicalHeight)") {
                return (max(1, fallbackMode.logicalWidth / 2), max(1, fallbackMode.logicalHeight / 2))
            }
            return (max(1, fallbackMode.logicalWidth), max(1, fallbackMode.logicalHeight))
        }

        return (1920, 1080)
    }

    private static func appendProportionalResolutions(
        scales: [Double],
        nativePixelWidth: Int,
        nativePixelHeight: Int,
        into candidates: inout [CustomLogicalResolution]
    ) {
        for scale in scales {
            let w = alignEven(Int((Double(nativePixelWidth) * scale).rounded()))
            let h = alignEven(Int((Double(nativePixelHeight) * scale).rounded()))
            candidates.append(CustomLogicalResolution(width: w, height: h))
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

/// 统一封装 CoreGraphics 与 SkyLight 显示模式候选参数，供无 AppKit/CoreGraphics 依赖的 Core 单元测试与策略筛选复用。
public struct DisplayModeCandidate: Equatable, Sendable {
    public let modeNumber: Int32
    public let logicalWidth: Int
    public let logicalHeight: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double
    public let scale: Double
    public let depth: UInt32
    public let flags: UInt32
    public let isCurrent: Bool

    public init(
        modeNumber: Int32,
        logicalWidth: Int,
        logicalHeight: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        refreshRate: Double,
        scale: Double,
        depth: UInt32 = 8,
        flags: UInt32 = 0,
        isCurrent: Bool = false
    ) {
        self.modeNumber = modeNumber
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
        self.scale = scale
        self.depth = depth
        self.flags = flags
        self.isCurrent = isCurrent
    }

    public var isHiDPI: Bool {
        pixelWidth >= logicalWidth * 2 && pixelHeight >= logicalHeight * 2
    }

    public var descriptor: DisplayModeDescriptor {
        DisplayModeDescriptor(
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            refreshRate: refreshRate
        )
    }
}

/// 显示模式过滤器与排序器：兼容 Apple Silicon 的 `freq == 0` 自动时序、匹配 32 位 SDR 色深并按刷新率降档容错。
public enum DisplayModeSelector {
    public static let unusableModeFlag: UInt32 = 0x4000_0000
    public static let interlacedModeFlag: UInt32 = 0x0000_0040
    public static let stretchedModeFlag: UInt32 = 0x0000_0800

    public static func isUsableModeFlags(_ flags: UInt32) -> Bool {
        (flags & (unusableModeFlag | interlacedModeFlag | stretchedModeFlag)) == 0
    }

    public static func rankedHiDPICandidates(
        modes: [DisplayModeCandidate],
        targetLogicalWidth: Int,
        targetLogicalHeight: Int,
        preferredRefreshRate: Double,
        preferredDepth: UInt32? = nil,
        validRefreshRatesHz: Set<Int> = []
    ) -> [DisplayModeCandidate] {
        rankedCandidates(
            modes: modes,
            targetLogicalWidth: targetLogicalWidth,
            targetLogicalHeight: targetLogicalHeight,
            requireHiDPI: true,
            preferredRefreshRate: preferredRefreshRate,
            preferredDepth: preferredDepth,
            validRefreshRatesHz: validRefreshRatesHz
        )
    }

    public static func rankedLoDPICandidates(
        modes: [DisplayModeCandidate],
        targetLogicalWidth: Int,
        targetLogicalHeight: Int,
        preferredRefreshRate: Double,
        preferredDepth: UInt32? = nil,
        validRefreshRatesHz: Set<Int> = []
    ) -> [DisplayModeCandidate] {
        rankedCandidates(
            modes: modes,
            targetLogicalWidth: targetLogicalWidth,
            targetLogicalHeight: targetLogicalHeight,
            requireHiDPI: false,
            preferredRefreshRate: preferredRefreshRate,
            preferredDepth: preferredDepth,
            validRefreshRatesHz: validRefreshRatesHz
        )
    }

    private static func rankedCandidates(
        modes: [DisplayModeCandidate],
        targetLogicalWidth: Int,
        targetLogicalHeight: Int,
        requireHiDPI: Bool,
        preferredRefreshRate: Double,
        preferredDepth: UInt32?,
        validRefreshRatesHz: Set<Int>
    ) -> [DisplayModeCandidate] {
        let filtered = modes.filter { mode in
            guard isUsableModeFlags(mode.flags) else { return false }
            guard mode.logicalWidth == targetLogicalWidth,
                  mode.logicalHeight == targetLogicalHeight else {
                return false
            }
            if requireHiDPI {
                guard mode.isHiDPI else { return false }
            } else {
                guard !mode.isHiDPI else { return false }
            }

            // Apple Silicon 上部分由 WindowServer 托管时序的 HiDPI/原生模式上报 refreshRate == 0
            if mode.refreshRate > 0, !validRefreshRatesHz.isEmpty {
                let hz = Int(mode.refreshRate.rounded())
                guard validRefreshRatesHz.contains(where: { abs($0 - hz) <= 2 }) else {
                    return false
                }
            }
            return true
        }

        let effectivePreferredDepth = preferredDepth ?? 8

        func refreshPriority(_ hz: Double) -> (tier: Int, distance: Double) {
            if preferredRefreshRate > 0, hz > 0, abs(hz - preferredRefreshRate) <= 2.0 {
                return (0, abs(hz - preferredRefreshRate))
            }
            let stepLadder: [Double] = [120, 100, 75, 60]
            if hz > 0 {
                for (index, target) in stepLadder.enumerated() {
                    let allowedUpper = preferredRefreshRate > 0 ? preferredRefreshRate + 2.0 : Double.greatestFiniteMagnitude
                    if hz <= allowedUpper, abs(hz - target) <= 2.0 {
                        return (1 + index, abs(hz - target))
                    }
                }
            }
            // freq == 0（Auto/VRR）排在显式标准高刷之后、偏低刷新率之前，确保高刷可用时优先匹配高刷，否则顺利切入 Apple Silicon 托管时序
            if hz == 0 {
                return (10, 0)
            }
            return (20, -hz)
        }

        var deduplicatedByModeNumber: [Int32: DisplayModeCandidate] = [:]
        for candidate in filtered {
            if deduplicatedByModeNumber[candidate.modeNumber] == nil {
                deduplicatedByModeNumber[candidate.modeNumber] = candidate
            }
        }

        return deduplicatedByModeNumber.values.sorted { lhs, rhs in
            let lhsPreferredDepth = (lhs.depth == effectivePreferredDepth)
            let rhsPreferredDepth = (rhs.depth == effectivePreferredDepth)
            if lhsPreferredDepth != rhsPreferredDepth { return lhsPreferredDepth }

            let lhsSDRDepth = (lhs.depth == 8)
            let rhsSDRDepth = (rhs.depth == 8)
            if lhsSDRDepth != rhsSDRDepth { return lhsSDRDepth }

            let lhsRefresh = refreshPriority(lhs.refreshRate)
            let rhsRefresh = refreshPriority(rhs.refreshRate)
            if lhsRefresh.tier != rhsRefresh.tier { return lhsRefresh.tier < rhsRefresh.tier }
            if lhsRefresh.distance != rhsRefresh.distance { return lhsRefresh.distance < rhsRefresh.distance }

            let lhsExactTwoX = (lhs.pixelWidth == lhs.logicalWidth * 2 && lhs.pixelHeight == lhs.logicalHeight * 2)
            let rhsExactTwoX = (rhs.pixelWidth == rhs.logicalWidth * 2 && rhs.pixelHeight == rhs.logicalHeight * 2)
            if requireHiDPI && lhsExactTwoX != rhsExactTwoX {
                return lhsExactTwoX
            }

            if lhs.modeNumber != rhs.modeNumber {
                return lhs.modeNumber < rhs.modeNumber
            }
            return lhs.refreshRate > rhs.refreshRate
        }
    }
}

/// 切换后回读校验：确认逻辑桌面未缩水，且外接显示器未落入 2× 后端对应的超大 1× LoDPI 桌面（例如 2K 屏误切为 5120×2880@1×）。
public enum ModeSwitchVerification {
    public static func matches(
        actual: DisplayModeDescriptor,
        expectedLogicalWidth: Int,
        expectedLogicalHeight: Int,
        requireHiDPI: Bool
    ) -> Bool {
        guard actual.logicalWidth == expectedLogicalWidth,
              actual.logicalHeight == expectedLogicalHeight else {
            return false
        }
        return !requireHiDPI || (
            actual.isNativeHiDPI
                && actual.pixelWidth >= expectedLogicalWidth * 2
                && actual.pixelHeight >= expectedLogicalHeight * 2
        )
    }

    public static func isOversizedLoDPI(
        actualLogicalWidth: Int,
        actualLogicalHeight: Int,
        nativePixelWidth: Int,
        nativePixelHeight: Int,
        isHiDPI: Bool
    ) -> Bool {
        guard !isHiDPI, nativePixelWidth > 0, nativePixelHeight > 0 else {
            return false
        }
        return actualLogicalWidth > nativePixelWidth || actualLogicalHeight > nativePixelHeight
    }
}
