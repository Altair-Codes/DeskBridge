import Foundation

/// 摄像头单帧采样的纯数值化环境光特征（不包含任何图像像素）。
public struct AmbientLightReading: Equatable, Sendable {
    public let luma: Double
    public let meanR: Double
    public let meanG: Double
    public let meanB: Double
    public let estimatedKelvin: Double
    public let timestamp: Date

    public init(
        luma: Double,
        meanR: Double,
        meanG: Double,
        meanB: Double,
        estimatedKelvin: Double,
        timestamp: Date = Date()
    ) {
        self.luma = min(max(luma, 0.0), 1.0)
        self.meanR = min(max(meanR, 0.0), 1.0)
        self.meanG = min(max(meanG, 0.0), 1.0)
        self.meanB = min(max(meanB, 0.0), 1.0)
        self.estimatedKelvin = min(max(estimatedKelvin, ColorTemperatureMath.minKelvin), ColorTemperatureMath.maxKelvin)
        self.timestamp = timestamp
    }

    public static func fromRGB(meanR: Double, meanG: Double, meanB: Double, timestamp: Date = Date()) -> AmbientLightReading {
        let r = min(max(meanR, 0.0), 1.0)
        let g = min(max(meanG, 0.0), 1.0)
        let b = min(max(meanB, 0.0), 1.0)
        let luma = min(max(0.2126 * r + 0.7152 * g + 0.0722 * b, 0.0), 1.0)

        // 按环境光蓝红比估算环境色温（白炽暖光 -> 3000K，日光/中性 -> 6000~6500K，偏冷白 -> 7500K+）
        let ratio = (b + 0.02) / (r + 0.02)
        let kelvin: Double
        if ratio <= 1.0 {
            let t = min(max((ratio - 0.55) / 0.45, 0.0), 1.0)
            kelvin = 3000.0 + t * 3500.0
        } else {
            let t = min(max((ratio - 1.0) / 0.45, 0.0), 1.0)
            kelvin = 6500.0 + t * 1700.0
        }

        return AmbientLightReading(
            luma: luma,
            meanR: r,
            meanG: g,
            meanB: b,
            estimatedKelvin: kelvin,
            timestamp: timestamp
        )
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
    /// 根据环境亮度计算推荐显示器亮度，内建死区阈值避免亮度轻微抖动时反复写入 DDC。
    public static func recommendedBrightness(
        luma: Double,
        currentBrightness: Double,
        sensitivity: Double = 1.0,
        deadband: Double = 0.03
    ) -> Double {
        let clampedLuma = min(max(luma, 0.0), 1.0)
        let sens = min(max(sensitivity, 0.4), 1.6)
        // 暗光下维持可辨识最低亮度 0.22，中高频环境随开方曲线平滑上升
        let baseTarget = 0.22 + 0.78 * pow(clampedLuma, 0.65 / sens)
        let target = min(max(baseTarget, 0.20), 1.0)
        if abs(target - currentBrightness) < deadband {
            return currentBrightness
        }
        // 指数阻尼平滑接近目标值
        return min(max(currentBrightness + (target - currentBrightness) * 0.55, 0.20), 1.0)
    }

    /// 模拟原彩显示（True Tone）：根据环境光估计色温相对 6500K 的偏移计算温和 RGB 色彩比例补偿。
    public static func trueToneRGBGain(reading: AmbientLightReading, strength: Double = 0.65) -> RGBGain {
        let clampedStrength = min(max(strength, 0.0), 1.0)
        guard clampedStrength > 0.01 else {
            return RGBGain(red: 1.0, green: 1.0, blue: 1.0)
        }
        // 以中性 6500K 为中心向环境色温温和靠拢（最大偏移限定在 4600K..7200K 以免严重偏色）
        let blendedKelvin = 6500.0 + (reading.estimatedKelvin - 6500.0) * (0.45 * clampedStrength)
        let safeKelvin = min(max(blendedKelvin, 4600.0), 7200.0)
        let gain = ColorTemperatureMath.rgbGain(forKelvin: safeKelvin)
        return RGBGain(
            red: min(max(gain.red, 0.78), 1.05),
            green: min(max(gain.green, 0.78), 1.05),
            blue: min(max(gain.blue, 0.72), 1.05)
        )
    }
}

public enum EffectiveColorSource: Equatable, Sendable {
    case baseline
    case eyeCare(blend: Double)
    case trueTone
    case eyeCareAndTrueTone
    case appAccurate(appName: String)
    case appCustom(appName: String)

    public var badgeTitle: String? {
        switch self {
        case .baseline: return nil
        case .eyeCare: return "护眼生效中"
        case .trueTone: return "原彩适应中"
        case .eyeCareAndTrueTone: return "护眼 + 原彩"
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

/// 分层色彩合成引擎：
/// - 若命中已启用的「按 App 调色规则」，最高优先级接管（精准直通旁路护眼原彩，或应用 App 专属调色与 ICC）；
/// - 否则将「手动基础图像调整 × 定时护眼平滑渐变 × 摄像头原彩补偿」自然叠加合成。
public enum ColorPipelineEngine {
    public static func resolve(
        displayPreference: DisplayPreference,
        effectiveSoftwareBrightness: Double,
        eyeCare: EyeCareSchedulePreference,
        now: Date = Date(),
        ambientCamera: AmbientCameraPreference,
        ambientReading: AmbientLightReading?,
        frontmostBundleID: String?,
        perAppRules: [PerAppColorRule]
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
        let baseKelvin = displayPreference.colorAdjustEnabled
            ? displayPreference.colorTemperatureKelvin
            : ColorTemperatureMath.neutralKelvin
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
            ? AmbientAdaptationMath.trueToneRGBGain(reading: ambientReading!, strength: ambientCamera.trueToneStrength)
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
        } else if trueToneActive {
            source = .trueTone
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
        userIntent: String
    ) -> String {
        var lines: [String] = [
            "请为以下 macOS 显示器推荐一组护眼、对比度舒适且色彩自然的实时调色参数：",
            "- 显示器：\(displayName)（物理分辨率 \(nativeResolution)）",
            "- 当前亮度：\(Int((currentBrightness * 100).rounded()))%"
        ]
        if let frontmostAppName, !frontmostAppName.isEmpty {
            lines.append("- 当前重点使用应用：\(frontmostAppName)")
        }
        if let ambientReading {
            lines.append(String(
                format: "- 摄像头环境光数值特征：亮度 %.0f%%，估算环境色温 %.0fK，环境 RGB 比例 R=%.2f G=%.2f B=%.2f（纯数值无图像）",
                ambientReading.luma * 100,
                ambientReading.estimatedKelvin,
                ambientReading.meanR,
                ambientReading.meanG,
                ambientReading.meanB
            ))
        } else {
            lines.append("- 环境光采样：暂未开启")
        }
        let cleanedIntent = userIntent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedIntent.isEmpty {
            lines.append("- 用户诉求：\(cleanedIntent)")
        }
        lines.append("""
        请严格只返回一段 JSON，不要附加任何多余文字或解释，字段如下：
        {
          "brightness": 0.2~1.0 的浮点数,
          "colorTemperatureKelvin": 2700~9000 的色温数值,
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
