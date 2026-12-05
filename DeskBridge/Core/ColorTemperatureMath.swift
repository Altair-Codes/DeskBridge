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
        let count = max(2, entries)
        let brightness = min(max(rawBrightness, minSoftwareBrightness), 1.0)
        let gamma = min(max(rawGamma, 0.5), 2.0)
        let kelvin = min(max(rawKelvin, minKelvin), maxKelvin)

        let isIdentity = abs(brightness - 1.0) < 0.005
            && abs(gamma - 1.0) < 0.005
            && abs(kelvin - neutralKelvin) < 25

        if isIdentity {
            if count == 256 {
                return GammaLUT(red: linear256, green: linear256, blue: linear256, isIdentity: true)
            }
            let linear = (0..<count).map { Float($0) / Float(count - 1) }
            return GammaLUT(red: linear, green: linear, blue: linear, isIdentity: true)
        }

        let gain = rgbGain(forKelvin: kelvin)
        let invDenom = Float(1.0 / Double(count - 1))
        let invGamma = Float(1.0 / gamma)
        let isLinearGamma = abs(gamma - 1.0) < 0.0005
        let rScale = Float(brightness * gain.red)
        let gScale = Float(brightness * gain.green)
        let bScale = Float(brightness * gain.blue)

        var red = [Float](repeating: 0, count: count)
        var green = [Float](repeating: 0, count: count)
        var blue = [Float](repeating: 0, count: count)

        red.withUnsafeMutableBufferPointer { rBuf in
            green.withUnsafeMutableBufferPointer { gBuf in
                blue.withUnsafeMutableBufferPointer { bBuf in
                    for i in 0..<count {
                        let x = Float(i) * invDenom
                        let base = isLinearGamma ? x : powf(x, invGamma)
                        let rv = base * rScale
                        let gv = base * gScale
                        let bv = base * bScale
                        rBuf[i] = rv > 1.0 ? 1.0 : (rv < 0.0 ? 0.0 : rv)
                        gBuf[i] = gv > 1.0 ? 1.0 : (gv < 0.0 ? 0.0 : gv)
                        bBuf[i] = bv > 1.0 ? 1.0 : (bv < 0.0 ? 0.0 : bv)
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

/// 对标 BetterDisplay「组合亮度」模型的软硬协同映射：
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
