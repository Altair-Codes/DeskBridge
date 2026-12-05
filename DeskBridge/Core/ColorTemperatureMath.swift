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
}

public enum ColorTemperatureMath {
    public static let minKelvin: Double = 2700
    public static let maxKelvin: Double = 9000
    public static let neutralKelvin: Double = 6500
    public static let minSoftwareBrightness: Double = 0.15

    private static let neutralBaseline = rawTannerRGB(kelvin: neutralKelvin)
    private static let linear256: [Float] = (0..<256).map { Float($0) / 255.0 }

    public static func rgbGain(forKelvin rawKelvin: Double) -> RGBGain {
        let kelvin = min(max(rawKelvin, minKelvin), maxKelvin)
        if abs(kelvin - neutralKelvin) < 25 {
            return RGBGain(red: 1.0, green: 1.0, blue: 1.0)
        }
        let target = rawTannerRGB(kelvin: kelvin)
        let baseline = neutralBaseline
        let r = target.red / baseline.red
        let g = target.green / baseline.green
        let b = target.blue / baseline.blue
        let peak = max(r, max(g, b))
        guard peak > 0 else { return RGBGain(red: 1.0, green: 1.0, blue: 1.0) }
        return RGBGain(red: r / peak, green: g / peak, blue: b / peak)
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

    private static func rawTannerRGB(kelvin: Double) -> RGBGain {
        let temp = kelvin / 100.0
        let red: Double
        let green: Double
        let blue: Double

        if temp <= 66.0 {
            red = 255.0
            green = 99.4708025861 * log(temp) - 161.1195681661
            if temp <= 19.0 {
                blue = 0.0
            } else {
                blue = 138.5177312231 * log(temp - 10.0) - 305.0447927307
            }
        } else {
            red = 329.698727446 * pow(temp - 60.0, -0.1332047592)
            green = 288.1221695283 * pow(temp - 60.0, -0.0755148492)
            blue = 255.0
        }

        return RGBGain(
            red: min(max(red / 255.0, 0.01), 1.0),
            green: min(max(green / 255.0, 0.01), 1.0),
            blue: min(max(blue / 255.0, 0.01), 1.0)
        )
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
