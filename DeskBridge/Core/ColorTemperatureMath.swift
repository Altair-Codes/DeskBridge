import Foundation

public struct RGBGain: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

public struct GammaLUT: Equatable, Sendable {
    public let red: [Float]
    public let green: [Float]
    public let blue: [Float]
    public let isIdentity: Bool

    public init(red: [Float], green: [Float], blue: [Float], isIdentity: Bool) {
        self.red = red
        self.green = green
        self.blue = blue
        self.isIdentity = isIdentity
    }

    public static func identity(entries: Int = 256) -> GammaLUT {
        let count = max(2, entries)
        if count == 256 {
            return GammaLUT(red: ColorTemperatureMath.linear256, green: ColorTemperatureMath.linear256, blue: ColorTemperatureMath.linear256, isIdentity: true)
        }
        let linear = (0..<count).map { Float($0) / Float(count - 1) }
        return GammaLUT(red: linear, green: linear, blue: linear, isIdentity: true)
    }

    /// 将当前调色 LUT 复合叠乘在显示器原生 `vcgt` 基线曲线之上，避免覆盖 ColorSync 校色表。
    public func composed(over baseline: GammaLUT) -> GammaLUT {
        if baseline.isIdentity { return self }
        if isIdentity { return baseline }
        let count = red.count
        guard count == green.count, count == blue.count, count >= 2 else { return self }

        func sample(_ table: [Float], at normalized: Float) -> Float {
            guard table.count >= 2 else { return normalized }
            let clamped = min(max(normalized, 0.0), 1.0)
            let scaled = clamped * Float(table.count - 1)
            let lo = Int(scaled)
            let hi = min(lo + 1, table.count - 1)
            let frac = scaled - Float(lo)
            let value = table[lo] + (table[hi] - table[lo]) * frac
            return min(max(value, 0.0), 1.0)
        }

        var outR = [Float](repeating: 0, count: count)
        var outG = [Float](repeating: 0, count: count)
        var outB = [Float](repeating: 0, count: count)
        for i in 0..<count {
            outR[i] = sample(baseline.red, at: red[i])
            outG[i] = sample(baseline.green, at: green[i])
            outB[i] = sample(baseline.blue, at: blue[i])
        }
        return GammaLUT(red: outR, green: outG, blue: outB, isIdentity: false)
    }

    /// 按 smoothstep 缓动进度在两条逻辑 LUT 之间平滑插值，消除自动调色突变。
    public static func interpolated(from start: GammaLUT, to target: GammaLUT, progress rawProgress: Double) -> GammaLUT {
        let p = min(max(rawProgress, 0.0), 1.0)
        if p <= 0.0 { return start }
        if p >= 1.0 { return target }
        let count = min(start.red.count, target.red.count)
        guard count >= 2,
              start.green.count >= count, start.blue.count >= count,
              target.green.count >= count, target.blue.count >= count else {
            return target
        }

        let t = Float(p * p * (3.0 - 2.0 * p))
        var outR = [Float](repeating: 0, count: count)
        var outG = [Float](repeating: 0, count: count)
        var outB = [Float](repeating: 0, count: count)
        for i in 0..<count {
            outR[i] = min(max(start.red[i] + (target.red[i] - start.red[i]) * t, 0.0), 1.0)
            outG[i] = min(max(start.green[i] + (target.green[i] - start.green[i]) * t, 0.0), 1.0)
            outB[i] = min(max(start.blue[i] + (target.blue[i] - start.blue[i]) * t, 0.0), 1.0)
        }
        return GammaLUT(red: outR, green: outG, blue: outB, isIdentity: start.isIdentity && target.isIdentity)
    }
}

public enum ColorTemperatureMath {
    public static let minKelvin: Double = 2700
    public static let maxKelvin: Double = 9000
    public static let neutralKelvin: Double = 6500
    public static let minSoftwareBrightness: Double = 0.15

    fileprivate static let linear256: [Float] = (0..<256).map { Float($0) / 255.0 }
    private static let neutralLinearRGB = rawLinearIlluminantRGB(kelvin: neutralKelvin)

    /// 基于 CIE 1931 日光/普朗克轨迹 + Bradford 色适应空间计算白点传输增益：
    /// - 6500K 严格输出 `(1.0, 1.0, 1.0)`；
    /// - 在线性光域按最大通道归一化后再转回显示输出编码域，消除旧版 Tanner 公式的偏冷断层与通道过衰减。
    public static func rgbGain(forKelvin rawKelvin: Double) -> RGBGain {
        let kelvin = min(max(rawKelvin, minKelvin), maxKelvin)
        if abs(kelvin - neutralKelvin) < 25 {
            return RGBGain(red: 1.0, green: 1.0, blue: 1.0)
        }
        let target = rawLinearIlluminantRGB(kelvin: kelvin)
        let base = neutralLinearRGB
        let relR = max(target.red / max(base.red, 1e-4), 0.02)
        let relG = max(target.green / max(base.green, 1e-4), 0.02)
        let relB = max(target.blue / max(base.blue, 1e-4), 0.02)
        let peak = max(relR, max(relG, relB))
        guard peak > 0 else { return RGBGain(red: 1.0, green: 1.0, blue: 1.0) }

        let normR = relR / peak
        let normG = relG / peak
        let normB = relB / peak

        // CGSetDisplayTransferByTable 处于编码传输域，按 1/2.2 折算使实际发射光比例精准对齐物理白点
        let invDisplayGamma = 1.0 / 2.2
        return RGBGain(
            red: min(max(pow(normR, invDisplayGamma), 0.15), 1.0),
            green: min(max(pow(normG, invDisplayGamma), 0.15), 1.0),
            blue: min(max(pow(normB, invDisplayGamma), 0.15), 1.0)
        )
    }

    public static func buildGammaLUT(
        entries: Int = 256,
        brightness rawBrightness: Double = 1.0,
        gamma rawGamma: Double = 1.0,
        kelvin rawKelvin: Double = neutralKelvin
    ) -> GammaLUT {
        buildGammaLUT(
            entries: entries,
            brightness: rawBrightness,
            contrast: 0.0,
            gain: 1.0,
            gamma: rawGamma,
            gammaRGB: RGBGain(red: 1.0, green: 1.0, blue: 1.0),
            gainRGB: RGBGain(red: 1.0, green: 1.0, blue: 1.0),
            kelvin: rawKelvin,
            ambientTrueToneGain: RGBGain(red: 1.0, green: 1.0, blue: 1.0)
        )
    }

    public static func buildGammaLUT(
        entries: Int = 256,
        brightness rawBrightness: Double = 1.0,
        contrast rawContrast: Double = 0.0,
        gain rawGain: Double = 1.0,
        gamma rawGamma: Double = 1.0,
        gammaRGB: RGBGain = RGBGain(red: 1.0, green: 1.0, blue: 1.0),
        gainRGB: RGBGain = RGBGain(red: 1.0, green: 1.0, blue: 1.0),
        kelvin rawKelvin: Double = neutralKelvin,
        ambientTrueToneGain: RGBGain = RGBGain(red: 1.0, green: 1.0, blue: 1.0)
    ) -> GammaLUT {
        let count = max(2, entries)
        let brightness = min(max(rawBrightness, minSoftwareBrightness), 1.0)
        let contrast = min(max(rawContrast, -0.5), 0.5)
        let overallGain = min(max(rawGain, 0.5), 1.5)
        let gamma = min(max(rawGamma, 0.5), 2.0)
        let kelvin = min(max(rawKelvin, minKelvin), maxKelvin)

        let gR = min(max(gamma * min(max(gammaRGB.red, 0.5), 2.0), 0.35), 3.0)
        let gG = min(max(gamma * min(max(gammaRGB.green, 0.5), 2.0), 0.35), 3.0)
        let gB = min(max(gamma * min(max(gammaRGB.blue, 0.5), 2.0), 0.35), 3.0)

        let kGainR = min(max(gainRGB.red, 0.5), 1.5)
        let kGainG = min(max(gainRGB.green, 0.5), 1.5)
        let kGainB = min(max(gainRGB.blue, 0.5), 1.5)

        let ttR = min(max(ambientTrueToneGain.red, 0.6), 1.3)
        let ttG = min(max(ambientTrueToneGain.green, 0.6), 1.3)
        let ttB = min(max(ambientTrueToneGain.blue, 0.6), 1.3)

        let isIdentity = abs(brightness - 1.0) < 0.005
            && abs(contrast) < 0.005
            && abs(overallGain - 1.0) < 0.005
            && abs(gR - 1.0) < 0.005
            && abs(gG - 1.0) < 0.005
            && abs(gB - 1.0) < 0.005
            && abs(kGainR - 1.0) < 0.005
            && abs(kGainG - 1.0) < 0.005
            && abs(kGainB - 1.0) < 0.005
            && abs(ttR - 1.0) < 0.005
            && abs(ttG - 1.0) < 0.005
            && abs(ttB - 1.0) < 0.005
            && abs(kelvin - neutralKelvin) < 25

        if isIdentity {
            if count == 256 {
                return GammaLUT(red: linear256, green: linear256, blue: linear256, isIdentity: true)
            }
            let linear = (0..<count).map { Float($0) / Float(count - 1) }
            return GammaLUT(red: linear, green: linear, blue: linear, isIdentity: true)
        }

        let kelvinGain = rgbGain(forKelvin: kelvin)
        let invDenom = Float(1.0 / Double(count - 1))
        let contrastFactor = Float(1.0 + contrast)
        let isDefaultContrast = abs(contrast) < 0.0005

        let invGammaR = Float(1.0 / gR)
        let invGammaG = Float(1.0 / gG)
        let invGammaB = Float(1.0 / gB)
        let isLinearR = abs(gR - 1.0) < 0.0005
        let isLinearG = abs(gG - 1.0) < 0.0005
        let isLinearB = abs(gB - 1.0) < 0.0005

        let rScale = Float(brightness * overallGain * kGainR * kelvinGain.red * ttR)
        let gScale = Float(brightness * overallGain * kGainG * kelvinGain.green * ttG)
        let bScale = Float(brightness * overallGain * kGainB * kelvinGain.blue * ttB)

        var red = [Float](repeating: 0, count: count)
        var green = [Float](repeating: 0, count: count)
        var blue = [Float](repeating: 0, count: count)

        @inline(__always)
        func mapSample(_ x: Float, invGamma: Float, isLinear: Bool, scale: Float) -> Float {
            var base = isLinear ? x : powf(x, invGamma)
            if !isDefaultContrast {
                base = (base - 0.5) * contrastFactor + 0.5
                if base < 0.0 { base = 0.0 }
                else if base > 1.0 { base = 1.0 }
            }
            let val = base * scale
            return val > 1.0 ? 1.0 : (val < 0.0 ? 0.0 : val)
        }

        red.withUnsafeMutableBufferPointer { rBuf in
            green.withUnsafeMutableBufferPointer { gBuf in
                blue.withUnsafeMutableBufferPointer { bBuf in
                    for i in 0..<count {
                        let x = Float(i) * invDenom
                        rBuf[i] = mapSample(x, invGamma: invGammaR, isLinear: isLinearR, scale: rScale)
                        gBuf[i] = mapSample(x, invGamma: invGammaG, isLinear: isLinearG, scale: gScale)
                        bBuf[i] = mapSample(x, invGamma: invGammaB, isLinear: isLinearB, scale: bScale)
                    }
                }
            }
        }
        return GammaLUT(red: red, green: green, blue: blue, isIdentity: false)
    }

    private static func rawLinearIlluminantRGB(kelvin: Double) -> RGBGain {
        let t = min(max(kelvin, minKelvin), maxKelvin)
        let xy: (x: Double, y: Double)
        if t <= 3800.0 {
            xy = planckianChromaticity(kelvin: t)
        } else if t >= 4200.0 {
            xy = daylightChromaticity(kelvin: t)
        } else {
            let p = planckianChromaticity(kelvin: t)
            let d = daylightChromaticity(kelvin: t)
            let alpha = (t - 3800.0) / 400.0
            let w = alpha * alpha * (3.0 - 2.0 * alpha)
            xy = (p.x + (d.x - p.x) * w, p.y + (d.y - p.y) * w)
        }

        let safeY = max(xy.y, 0.05)
        let capX = xy.x / safeY
        let capY = 1.0
        let capZ = (1.0 - xy.x - safeY) / safeY

        // Bradford 锥体响应矩阵对 D65 -> 目标白点进行色适应后转入线性 sRGB
        let lmsD65 = bradfordLMS(x: 0.95047, y: 1.00000, z: 1.08883)
        let lmsTarget = bradfordLMS(x: capX, y: capY, z: capZ)

        // 先直接计算目标白点对应的线性 sRGB 发射比例（再由 Bradford 比率温和约束避免极端高色温越界）
        let rLin = 3.2404542 * capX - 1.5371385 * capY - 0.4985314 * capZ
        let gLin = -0.9692660 * capX + 1.8760108 * capY + 0.0415560 * capZ
        let bLin = 0.0556434 * capX - 0.2040259 * capY + 1.0572252 * capZ

        // 结合 Bradford 通道稳定化系数保证全区间平滑非负
        let stabR = max(lmsTarget.l / max(lmsD65.l, 1e-4), 0.1)
        let stabG = max(lmsTarget.m / max(lmsD65.m, 1e-4), 0.1)
        let stabB = max(lmsTarget.s / max(lmsD65.s, 1e-4), 0.1)
        let mixedR = max(0.85 * max(rLin, 0.02) + 0.15 * stabR, 0.02)
        let mixedG = max(0.85 * max(gLin, 0.02) + 0.15 * stabG, 0.02)
        let mixedB = max(0.85 * max(bLin, 0.02) + 0.15 * stabB, 0.02)
        return RGBGain(red: mixedR, green: mixedG, blue: mixedB)
    }

    private static func bradfordLMS(x: Double, y: Double, z: Double) -> (l: Double, m: Double, s: Double) {
        let l = 0.8951000 * x + 0.2664000 * y - 0.1614000 * z
        let m = -0.7502000 * x + 1.7135000 * y + 0.0367000 * z
        let s = 0.0389000 * x - 0.0685000 * y + 1.0296000 * z
        return (l, m, s)
    }

    private static func daylightChromaticity(kelvin: Double) -> (x: Double, y: Double) {
        let t = max(kelvin, 4000.0)
        let x: Double
        if t <= 7000.0 {
            x = -4.6070e9 / (t * t * t) + 2.9678e6 / (t * t) + 0.09911e3 / t + 0.244063
        } else {
            x = -2.0064e9 / (t * t * t) + 1.9018e6 / (t * t) + 0.24748e3 / t + 0.237040
        }
        let y = -3.000 * x * x + 2.870 * x - 0.275
        return (x, y)
    }

    private static func planckianChromaticity(kelvin: Double) -> (x: Double, y: Double) {
        let t = min(max(kelvin, 1667.0), 4000.0)
        let x = -0.2661239e9 / (t * t * t) - 0.2343589e6 / (t * t) + 0.8776956e3 / t + 0.179910
        let y = -1.1063814 * x * x * x - 1.34811020 * x * x + 2.18555832 * x - 0.20219683
        return (x, y)
    }
}

public struct CombinedBrightnessOutput: Equatable, Sendable {
    public let hardwareRatio: Double
    public let softwareBrightness: Double

    public init(hardwareRatio: Double, softwareBrightness: Double) {
        self.hardwareRatio = hardwareRatio
        self.softwareBrightness = softwareBrightness
    }
}

/// 「组合亮度」模型的软硬协同映射：
/// - `0% ... 20%`：硬件背光保持 `0%`，软件 Gamma LUT 从 `0.18` 到 `1.0` 无级连续调暗；
/// - `20% ... 100%`：软件保持 `1.0` 单位增益，硬件背光线性覆盖 `0% ... 100%`。
public enum CombinedBrightnessMath {
    public static let softwareCutoff: Double = 0.20
    public static let minSoftwareBrightness: Double = 0.18

    public static func decompose(_ combined: Double) -> CombinedBrightnessOutput {
        let clamped = min(max(combined, 0.0), 1.0)
        if clamped <= softwareCutoff {
            let t = clamped / softwareCutoff
            let sw = minSoftwareBrightness + t * (1.0 - minSoftwareBrightness)
            return CombinedBrightnessOutput(hardwareRatio: 0.0, softwareBrightness: sw)
        }
        let hw = (clamped - softwareCutoff) / (1.0 - softwareCutoff)
        return CombinedBrightnessOutput(hardwareRatio: min(max(hw, 0.0), 1.0), softwareBrightness: 1.0)
    }

    public static func combine(hardwareRatio: Double, softwareBrightness: Double) -> Double {
        let hw = min(max(hardwareRatio, 0.0), 1.0)
        let sw = min(max(softwareBrightness, minSoftwareBrightness), 1.0)
        if hw <= 0.005 && sw < 0.995 {
            let t = (sw - minSoftwareBrightness) / (1.0 - minSoftwareBrightness)
            return min(max(t * softwareCutoff, 0.0), softwareCutoff)
        }
        return min(max(softwareCutoff + hw * (1.0 - softwareCutoff), 0.0), 1.0)
    }
}
