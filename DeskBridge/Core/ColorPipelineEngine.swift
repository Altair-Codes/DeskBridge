import Foundation

/// 摄像头单帧采样的纯数值化环境光特征（不包含任何图像像素）。
public struct AmbientLightReading: Equatable, Sendable {
    public let luma: Double
    public let meanR: Double
    public let meanG: Double
    public let meanB: Double
    public let rawR: Double
    public let rawG: Double
    public let rawB: Double
    public let estimatedKelvin: Double
    public let isCalibrated: Bool
    public let timestamp: Date

    public init(
        luma: Double,
        meanR: Double,
        meanG: Double,
        meanB: Double,
        estimatedKelvin: Double,
        timestamp: Date = Date(),
        rawR: Double? = nil,
        rawG: Double? = nil,
        rawB: Double? = nil,
        isCalibrated: Bool = false
    ) {
        self.luma = min(max(luma, 0.0), 1.0)
        self.meanR = min(max(meanR, 0.0), 1.0)
        self.meanG = min(max(meanG, 0.0), 1.0)
        self.meanB = min(max(meanB, 0.0), 1.0)
        self.rawR = min(max(rawR ?? meanR, 0.0), 1.0)
        self.rawG = min(max(rawG ?? meanG, 0.0), 1.0)
        self.rawB = min(max(rawB ?? meanB, 0.0), 1.0)
        self.estimatedKelvin = min(max(estimatedKelvin, ColorTemperatureMath.minKelvin), ColorTemperatureMath.maxKelvin)
        self.isCalibrated = isCalibrated
        self.timestamp = timestamp
    }

    public static func fromRGB(
        meanR: Double,
        meanG: Double,
        meanB: Double,
        calibration: CameraCalibrationProfile? = nil,
        timestamp: Date = Date()
    ) -> AmbientLightReading {
        let rawR = min(max(meanR, 0.0), 1.0)
        let rawG = min(max(meanG, 0.0), 1.0)
        let rawB = min(max(meanB, 0.0), 1.0)

        let r: Double
        let g: Double
        let b: Double
        let calibrated: Bool
        if let calibration {
            r = min(max(rawR * calibration.gainR, 0.0), 1.0)
            g = min(max(rawG * calibration.gainG, 0.0), 1.0)
            b = min(max(rawB * calibration.gainB, 0.0), 1.0)
            calibrated = true
        } else {
            r = rawR
            g = rawG
            b = rawB
            calibrated = false
        }

        let luma = min(max(0.2126 * r + 0.7152 * g + 0.0722 * b, 0.0), 1.0)

        // 按环境光蓝红比估算环境色温（加入中性死区，减少低端传感器轻度蓝偏造成的假冷跳变）
        let ratio = (b + 0.03) / (r + 0.03)
        let kelvin: Double
        if ratio <= 1.02 {
            let t = min(max((ratio - 0.55) / 0.47, 0.0), 1.0)
            kelvin = 3000.0 + t * 3500.0
        } else {
            let t = min(max((ratio - 1.02) / 0.55, 0.0), 1.0)
            kelvin = 6500.0 + t * 1300.0
        }

        return AmbientLightReading(
            luma: luma,
            meanR: r,
            meanG: g,
            meanB: b,
            estimatedKelvin: kelvin,
            timestamp: timestamp,
            rawR: rawR,
            rawG: rawG,
            rawB: rawB,
            isCalibrated: calibrated
        )
    }
}

/// 滞回与死区状态机：
/// 仅当环境亮度变化 >= 12% 或估算色温变化 >= 350K 且连续 2 次同向确认（或剧变直通）时才更新屏幕目标，稳态纹丝不动。
public struct AmbientHysteresisState: Equatable, Sendable {
    public static let lumaDeadband: Double = 0.12
    public static let kelvinDeadband: Double = 350.0
    public static let dramaticLumaJump: Double = 0.22
    public static let dramaticKelvinJump: Double = 600.0
    public static let confirmationsRequired: Int = 2

    public private(set) var committedReading: AmbientLightReading?
    private var pendingDirection: Int = 0
    private var pendingCount: Int = 0

    public init() {}

    public mutating func reset() {
        committedReading = nil
        pendingDirection = 0
        pendingCount = 0
    }

    public mutating func ingest(
        _ sample: AmbientLightReading,
        forceCommit: Bool = false
    ) -> (committed: AmbientLightReading, didChange: Bool) {
        guard let current = committedReading, !forceCommit else {
            committedReading = sample
            pendingDirection = 0
            pendingCount = 0
            return (sample, true)
        }

        let dLuma = sample.luma - current.luma
        let dKelvin = sample.estimatedKelvin - current.estimatedKelvin
        let exceedsLuma = abs(dLuma) >= Self.lumaDeadband
        let exceedsKelvin = abs(dKelvin) >= Self.kelvinDeadband

        guard exceedsLuma || exceedsKelvin else {
            pendingDirection = 0
            pendingCount = 0
            return (current, false)
        }

        // 明显开关顶灯等剧变直接切换；温和越界需连续 2 次同向确认
        if abs(dLuma) >= Self.dramaticLumaJump || abs(dKelvin) >= Self.dramaticKelvinJump {
            committedReading = sample
            pendingDirection = 0
            pendingCount = 0
            return (sample, true)
        }

        let direction: Int
        if abs(dKelvin) >= Self.kelvinDeadband {
            direction = dKelvin >= 0 ? 1 : -1
        } else {
            direction = dLuma >= 0 ? 2 : -2
        }

        if direction == pendingDirection {
            pendingCount += 1
        } else {
            pendingDirection = direction
            pendingCount = 1
        }

        if pendingCount >= Self.confirmationsRequired {
            committedReading = sample
            pendingDirection = 0
            pendingCount = 0
            return (sample, true)
        }

        return (current, false)
    }
}

public enum EyeCareMath {
    /// 计算指定时刻（当天 0 点起分钟数）的护眼强度权重 `[0.0, 1.0]`，支持跨午夜时段与 smoothstep 渐入渐出。
    public static func blendWeight(
        schedule: EyeCareSchedulePreference,
        atMinutesSinceMidnight rawMinute: Int
    ) -> Double {
        guard schedule.enabled else { return 0.0 }
        guard schedule.scheduleEnabled else { return 1.0 }

        let minute = ((rawMinute % 1440) + 1440) % 1440
        let start = max(0, min(schedule.startHour, 23)) * 60 + max(0, min(schedule.startMinute, 59))
        let end = max(0, min(schedule.endHour, 23)) * 60 + max(0, min(schedule.endMinute, 59))
        if start == end {
            return 1.0
        }

        let transition = Double(max(1, min(schedule.transitionMinutes, 120)))
        let duration: Int
        let elapsed: Int
        if start < end {
            duration = end - start
            guard minute >= start && minute < end else { return 0.0 }
            elapsed = minute - start
        } else {
            duration = (1440 - start) + end
            if minute >= start {
                elapsed = minute - start
            } else if minute < end {
                elapsed = (1440 - start) + minute
            } else {
                return 0.0
            }
        }

        let remaining = duration - elapsed
        let fadeIn = smoothstep(min(Double(elapsed) / transition, 1.0))
        let fadeOut = smoothstep(min(Double(remaining) / transition, 1.0))
        return min(fadeIn, fadeOut)
    }

    public static func minutesSinceMidnight(for date: Date, calendar: Calendar = .current) -> Int {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        return (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
    }

    private static func smoothstep(_ t: Double) -> Double {
        let c = min(max(t, 0.0), 1.0)
        return c * c * (3.0 - 2.0 * c)
    }
}

public enum AmbientAdaptationMath {
    /// 根据环境亮度计算推荐显示器亮度，内建死区阈值并尊重用户手动偏好偏移（Bias）。
    public static func recommendedBrightness(
        luma: Double,
        currentBrightness: Double,
        sensitivity: Double = 1.0,
        deadband: Double = 0.06,
        manualBias: Double = 0.0,
        aiAnchor: AIAdaptationAnchor? = nil
    ) -> Double {
        let clampedLuma = min(max(luma, 0.0), 1.0)
        let sens = min(max(sensitivity, 0.4), 1.6)
        let target: Double
        if let aiAnchor {
            let baseLuma = aiAnchor.anchorAmbientLuma ?? clampedLuma
            let delta = (clampedLuma - baseLuma) * 0.35 * sens
            target = min(max(aiAnchor.targetBrightness + delta + manualBias, 0.20), 1.0)
        } else {
            // 暗光下维持可辨识最低亮度 0.24，中高频环境随开方曲线平滑上升，并叠加个人偏移
            let baseTarget = 0.24 + 0.76 * pow(clampedLuma, 0.65 / sens) + manualBias
            target = min(max(baseTarget, 0.20), 1.0)
        }
        if abs(target - currentBrightness) < deadband {
            return currentBrightness
        }
        return min(max(currentBrightness + (target - currentBrightness) * 0.55, 0.20), 1.0)
    }

    /// 融合「日照先验 + 摄像头校准顶光 + AI 锚点」计算温和原彩 RGB 补偿：
    /// - 默认不允许向 >6500K 冷蓝方向漂移，杜绝室内冷色偏；
    /// - 若处于 AI 锚定跟踪模式下，仅围绕 AI 锚定时的环境色温计算相对偏移 `Δ`，避免双重叠乘。
    public static func fusedAmbientKelvin(
        reading: AmbientLightReading,
        solarTarget: SolarLightingTarget? = nil,
        allowCoolShiftAbove6500K: Bool = false
    ) -> Double {
        let rawCamKelvin = reading.estimatedKelvin
        let blended: Double
        if let solarTarget {
            let camWeight = reading.isCalibrated ? 0.75 : 0.40
            blended = rawCamKelvin * camWeight + solarTarget.suggestedKelvin * (1.0 - camWeight)
        } else {
            blended = rawCamKelvin
        }

        let hardUpper = allowCoolShiftAbove6500K ? 7000.0 : ColorTemperatureMath.neutralKelvin
        let solarUpper = solarTarget?.maxSafeKelvin ?? ColorTemperatureMath.neutralKelvin
        let upperLimit = min(hardUpper, allowCoolShiftAbove6500K ? hardUpper : solarUpper)
        return min(max(blended, 4200.0), upperLimit)
    }

    public static func trueToneRGBGain(
        reading: AmbientLightReading,
        strength: Double = 0.65,
        solarTarget: SolarLightingTarget? = nil,
        allowCoolShiftAbove6500K: Bool = false,
        aiAnchor: AIAdaptationAnchor? = nil
    ) -> RGBGain {
        let clampedStrength = min(max(strength, 0.0), 1.0)
        guard clampedStrength > 0.01 else {
            return RGBGain(red: 1.0, green: 1.0, blue: 1.0)
        }

        let fusedKelvin = fusedAmbientKelvin(
            reading: reading,
            solarTarget: solarTarget,
            allowCoolShiftAbove6500K: allowCoolShiftAbove6500K
        )

        let targetKelvin: Double
        if let aiAnchor {
            let anchorAmbient = aiAnchor.anchorAmbientKelvin ?? fusedKelvin
            let deltaKelvin = fusedKelvin - anchorAmbient
            if abs(deltaKelvin) < 180.0 {
                return RGBGain(red: 1.0, green: 1.0, blue: 1.0)
            }
            // 以 6500K 为中性点表达相对变化，避免与 AI 写入的 baseKelvin 叠加过暖/过冷
            targetKelvin = min(max(ColorTemperatureMath.neutralKelvin + deltaKelvin * 0.40 * clampedStrength, 4800.0), 7000.0)
        } else {
            let blendedKelvin = ColorTemperatureMath.neutralKelvin
                + (fusedKelvin - ColorTemperatureMath.neutralKelvin) * (0.52 * clampedStrength)
            targetKelvin = min(max(blendedKelvin, 4600.0), allowCoolShiftAbove6500K ? 7000.0 : ColorTemperatureMath.neutralKelvin)
        }

        let gain = ColorTemperatureMath.rgbGain(forKelvin: targetKelvin)
        return RGBGain(
            red: min(max(gain.red, 0.78), 1.02),
            green: min(max(gain.green, 0.78), 1.02),
            blue: min(max(gain.blue, 0.70), 1.02)
        )
    }
}

public enum EffectiveColorSource: Equatable, Sendable {
    case baseline
    case solar(phase: SolarDaylightPhase)
    case eyeCare(blend: Double)
    case trueTone
    case eyeCareAndTrueTone
    case aiAnchored
    case aiAnchoredTrueTone
    case appAccurate(appName: String)
    case appCustom(appName: String)

    public var badgeTitle: String? {
        switch self {
        case .baseline: return nil
        case .solar(let phase): return "日照 · \(phase.title)"
        case .eyeCare: return "护眼生效中"
        case .trueTone: return "原彩适应中"
        case .eyeCareAndTrueTone: return "护眼 + 原彩"
        case .aiAnchored: return "AI 方案生效中"
        case .aiAnchoredTrueTone: return "AI 锚点跟踪中"
        case .appAccurate(let app): return "\(app) · 精准直通"
        case .appCustom(let app): return "\(app) · 专属调色"
        }
    }
}

public struct EffectiveColorOutput: Equatable, Sendable {
    public let softwareBrightness: Double
    public let contrast: Double
    public let gain: Double
    public let gamma: Double
    public let gammaRGB: RGBGain
    public let gainRGB: RGBGain
    public let kelvin: Double
    public let ambientTrueToneGain: RGBGain
    public let brightnessOffset: Double
    public let preferredICCPath: String?
    public let source: EffectiveColorSource

    public func buildLUT(entries: Int = 256) -> GammaLUT {
        ColorTemperatureMath.buildGammaLUT(
            entries: entries,
            brightness: softwareBrightness,
            contrast: contrast,
            gain: gain,
            gamma: gamma,
            gammaRGB: gammaRGB,
            gainRGB: gainRGB,
            kelvin: kelvin,
            ambientTrueToneGain: ambientTrueToneGain
        )
    }
}

/// 分层色彩合成引擎（2×2 四态自适应 + 按 App 最高优先级）：
/// - 若命中已启用的「按 App 调色规则」，最高优先级接管（精准直通旁路护眼/原彩/日照，或应用 App 专属调色与 ICC）；
/// - 否则根据「摄像头开/关 × AI 锚点开/关」融合日照天文曲线、手动调色、定时护眼与原彩相对补偿。
public enum ColorPipelineEngine {
    public static func resolve(
        displayPreference: DisplayPreference,
        effectiveSoftwareBrightness: Double,
        eyeCare: EyeCareSchedulePreference,
        now: Date = Date(),
        ambientCamera: AmbientCameraPreference,
        ambientReading: AmbientLightReading?,
        frontmostBundleID: String?,
        perAppRules: [PerAppColorRule],
        solarLocation: SolarLocationPreference? = nil,
        aiAnchor: AIAdaptationAnchor? = nil
    ) -> EffectiveColorOutput {
        if let frontmostBundleID,
           let matchedRule = perAppRules.first(where: {
               $0.enabled && $0.bundleID.caseInsensitiveCompare(frontmostBundleID) == .orderedSame
           }) {
            switch matchedRule.mode {
            case .colorAccuratePassthrough:
                return EffectiveColorOutput(
                    softwareBrightness: effectiveSoftwareBrightness,
                    contrast: 0.0,
                    gain: 1.0,
                    gamma: 1.0,
                    gammaRGB: RGBGain(red: 1.0, green: 1.0, blue: 1.0),
                    gainRGB: RGBGain(red: 1.0, green: 1.0, blue: 1.0),
                    kelvin: ColorTemperatureMath.neutralKelvin,
                    ambientTrueToneGain: RGBGain(red: 1.0, green: 1.0, blue: 1.0),
                    brightnessOffset: matchedRule.brightnessOffset,
                    preferredICCPath: matchedRule.iccProfilePath,
                    source: .appAccurate(appName: matchedRule.appName)
                )
            case .custom:
                let adj = matchedRule.imageAdjustment
                return EffectiveColorOutput(
                    softwareBrightness: effectiveSoftwareBrightness,
                    contrast: adj.contrast,
                    gain: adj.gain,
                    gamma: adj.gamma,
                    gammaRGB: RGBGain(red: adj.gammaRed, green: adj.gammaGreen, blue: adj.gammaBlue),
                    gainRGB: RGBGain(red: adj.gainRed, green: adj.gainGreen, blue: adj.gainBlue),
                    kelvin: matchedRule.colorTemperatureKelvin,
                    ambientTrueToneGain: RGBGain(red: 1.0, green: 1.0, blue: 1.0),
                    brightnessOffset: matchedRule.brightnessOffset,
                    preferredICCPath: matchedRule.iccProfilePath,
                    source: .appCustom(appName: matchedRule.appName)
                )
            }
        }

        let adj = displayPreference.imageAdjustment
        let solarTarget: SolarLightingTarget? = {
            guard let solarLocation, solarLocation.enabled else { return nil }
            return SolarLightingEngine.lightingTarget(for: now, location: solarLocation)
        }()

        // 若用户未手动锁定色温且无 AI 锚点，无摄像头或日落阶段自然衔接 NOAA 日照色温曲线
        let solarActive = !displayPreference.colorAdjustEnabled
            && aiAnchor == nil
            && !ambientCamera.enabled
            && (solarTarget?.schedule.nightBlend ?? 0.0) > 0.02

        let baseKelvin: Double
        if displayPreference.colorAdjustEnabled {
            baseKelvin = displayPreference.colorTemperatureKelvin
        } else if let solarTarget, !ambientCamera.enabled, aiAnchor == nil {
            baseKelvin = solarTarget.suggestedKelvin
        } else {
            baseKelvin = ColorTemperatureMath.neutralKelvin
        }
        let baseGamma = displayPreference.colorAdjustEnabled ? displayPreference.gammaAdjust : 1.0

        let eyeCareBlend = EyeCareMath.blendWeight(
            schedule: eyeCare,
            atMinutesSinceMidnight: EyeCareMath.minutesSinceMidnight(for: now)
        )
        let targetEyeKelvin = min(max(eyeCare.targetKelvin, ColorTemperatureMath.minKelvin), ColorTemperatureMath.neutralKelvin)
        let finalKelvin = baseKelvin + (targetEyeKelvin - baseKelvin) * eyeCareBlend
        let blueSoftening = min(max(eyeCare.blueLightSoftening, 0.0), 0.35) * eyeCareBlend

        let trueToneActive = ambientCamera.enabled && ambientCamera.trueToneEnabled && ambientReading != nil
        let rawTrueTone = trueToneActive
            ? AmbientAdaptationMath.trueToneRGBGain(
                reading: ambientReading!,
                strength: ambientCamera.trueToneStrength,
                solarTarget: solarTarget,
                allowCoolShiftAbove6500K: ambientCamera.allowCoolShiftAbove6500K,
                aiAnchor: aiAnchor
            )
            : RGBGain(red: 1.0, green: 1.0, blue: 1.0)
        let combinedAmbient = RGBGain(
            red: rawTrueTone.red,
            green: rawTrueTone.green,
            blue: max(0.55, rawTrueTone.blue * (1.0 - blueSoftening))
        )

        let source: EffectiveColorSource
        if eyeCareBlend > 0.02 && trueToneActive {
            source = .eyeCareAndTrueTone
        } else if eyeCareBlend > 0.02 {
            source = .eyeCare(blend: eyeCareBlend)
        } else if aiAnchor != nil && trueToneActive {
            source = .aiAnchoredTrueTone
        } else if trueToneActive {
            source = .trueTone
        } else if aiAnchor != nil {
            source = .aiAnchored
        } else if solarActive, let solarTarget {
            source = .solar(phase: solarTarget.schedule.phase)
        } else {
            source = .baseline
        }

        return EffectiveColorOutput(
            softwareBrightness: effectiveSoftwareBrightness,
            contrast: adj.contrast,
            gain: adj.gain,
            gamma: baseGamma * adj.gamma,
            gammaRGB: RGBGain(red: adj.gammaRed, green: adj.gammaGreen, blue: adj.gammaBlue),
            gainRGB: RGBGain(red: adj.gainRed, green: adj.gainGreen, blue: adj.gainBlue),
            kelvin: finalKelvin,
            ambientTrueToneGain: combinedAmbient,
            brightnessOffset: 0.0,
            preferredICCPath: nil,
            source: source
        )
    }
}

/// MiniMax AI 调色建议输出结构与 Prompt/JSON 解析协议（纯 Swift 6 无网络依赖）。
public struct AIColorRecommendation: Codable, Equatable, Sendable {
    public let brightness: Double
    public let colorTemperatureKelvin: Double
    public let contrast: Double
    public let gamma: Double
    public let gainRed: Double
    public let gainGreen: Double
    public let gainBlue: Double
    public let rationale: String

    public init(
        brightness: Double,
        colorTemperatureKelvin: Double,
        contrast: Double,
        gamma: Double,
        gainRed: Double,
        gainGreen: Double,
        gainBlue: Double,
        rationale: String
    ) {
        self.brightness = min(max(brightness, 0.2), 1.0)
        self.colorTemperatureKelvin = min(max(colorTemperatureKelvin, ColorTemperatureMath.minKelvin), ColorTemperatureMath.maxKelvin)
        self.contrast = min(max(contrast, -0.5), 0.5)
        self.gamma = min(max(gamma, 0.5), 2.0)
        self.gainRed = min(max(gainRed, 0.5), 1.5)
        self.gainGreen = min(max(gainGreen, 0.5), 1.5)
        self.gainBlue = min(max(gainBlue, 0.5), 1.5)
        self.rationale = rationale
    }

    private enum CodingKeys: String, CodingKey {
        case brightness, colorTemperatureKelvin, contrast, gamma, gainRed, gainGreen, gainBlue, rationale
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let b = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? 0.75
        let k = try c.decodeIfPresent(Double.self, forKey: .colorTemperatureKelvin) ?? 6000
        let con = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0.0
        let gam = try c.decodeIfPresent(Double.self, forKey: .gamma) ?? 1.0
        let gr = try c.decodeIfPresent(Double.self, forKey: .gainRed) ?? 1.0
        let gg = try c.decodeIfPresent(Double.self, forKey: .gainGreen) ?? 1.0
        let gb = try c.decodeIfPresent(Double.self, forKey: .gainBlue) ?? 1.0
        let r = try c.decodeIfPresent(String.self, forKey: .rationale) ?? "已根据当前显示器与环境光特征给出平衡护眼调色方案。"
        self.init(
            brightness: b,
            colorTemperatureKelvin: k,
            contrast: con,
            gamma: gam,
            gainRed: gr,
            gainGreen: gg,
            gainBlue: gb,
            rationale: r
        )
    }
}

public enum MiniMaxColorProtocol {
    public static func buildUserPrompt(
        displayName: String,
        nativeResolution: String,
        currentBrightness: Double,
        frontmostAppName: String?,
        ambientReading: AmbientLightReading?,
        userIntent: String,
        now: Date = Date(),
        solarLocation: SolarLocationPreference? = nil,
        currentKelvin: Double = ColorTemperatureMath.neutralKelvin,
        currentContrast: Double = 0.0,
        currentGamma: Double = 1.0
    ) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.locale = Locale(identifier: "zh_CN")
        let timeString = formatter.string(from: now)

        var lines: [String] = [
            "请为以下 macOS 显示器推荐一组护眼、对比度舒适且色彩自然的实时调色参数：",
            "- 当前日期与本地时间：\(timeString)",
            "- 显示器：\(displayName)（物理分辨率 \(nativeResolution)）",
            String(
                format: "- 当前显示参数：亮度 %.0f%%，色温 %.0fK，对比度 %+.0f%%，Gamma %.2f",
                currentBrightness * 100,
                currentKelvin,
                currentContrast * 100,
                currentGamma
            )
        ]

        if let solarLocation, solarLocation.enabled {
            let sched = SolarLightingEngine.schedule(for: now, location: solarLocation)
            lines.append("- 所在地日照节律：\(sched.summaryText)，当前太阳高度角 \(String(format: "%.1f°", sched.solarElevationDegrees))")
        }

        if let frontmostAppName, !frontmostAppName.isEmpty {
            lines.append("- 当前重点使用应用：\(frontmostAppName)")
        }
        if let ambientReading {
            let calLabel = ambientReading.isCalibrated ? "已校准顶光" : "未校准原始值"
            lines.append(String(
                format: "- 摄像头环境顶光数值特征（%@）：亮度 %.0f%%，估算环境色温 %.0fK，校准后 RGB 比例 R=%.2f G=%.2f B=%.2f（纯数值无图像）",
                calLabel,
                ambientReading.luma * 100,
                ambientReading.estimatedKelvin,
                ambientReading.meanR,
                ambientReading.meanG,
                ambientReading.meanB
            ))
        } else {
            lines.append("- 环境光采样：暂未开启摄像头（请结合当前时间与当地日照天黑阶段给出合理建议）")
        }
        let cleanedIntent = userIntent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedIntent.isEmpty {
            lines.append("- 用户诉求：\(cleanedIntent)")
        }
        lines.append("""
        请严格只返回一段 JSON，不要附加任何多余文字或解释，字段如下：
        {
          "brightness": 0.2~1.0 的浮点数,
          "colorTemperatureKelvin": 2700~7500 的色温数值（室内默认不要高于 6500K 除非明确要求冷白）,
          "contrast": -0.5~0.5 的微调对比度（默认 0.0）,
          "gamma": 0.5~2.0 的伽马值（默认 1.0）,
          "gainRed": 0.5~1.5 的红色增益（默认 1.0）,
          "gainGreen": 0.5~1.5 的绿色增益（默认 1.0）,
          "gainBlue": 0.5~1.5 的蓝色增益（默认 1.0）,
          "rationale": "一句简短中文推荐理由"
        }
        """)
        return lines.joined(separator: "\n")
    }

    public static func parseRecommendation(fromAssistantContent rawContent: String) throws -> AIColorRecommendation {
        let trimmed = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        let jsonString: String
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start <= end {
            jsonString = String(trimmed[start...end])
        } else {
            jsonString = trimmed
        }
        guard let data = jsonString.data(using: .utf8) else {
            throw NSError(domain: "MiniMaxColorProtocol", code: -1, userInfo: [NSLocalizedDescriptionKey: "模型返回内容无法解码为 UTF-8"])
        }
        return try JSONDecoder().decode(AIColorRecommendation.self, from: data)
    }
}
