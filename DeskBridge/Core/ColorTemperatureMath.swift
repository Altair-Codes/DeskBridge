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

    public static func rgbGain(forKelvin rawKelvin: Double) -> RGBGain {
        let kelvin = min(max(rawKelvin, minKelvin), maxKelvin)
        if abs(kelvin - neutralKelvin) < 25 {
            return RGBGain(red: 1.0, green: 1.0, blue: 1.0)
        }
        let target = rawTannerRGB(kelvin: kelvin)
        let baseline = rawTannerRGB(kelvin: neutralKelvin)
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
            let linear = (0..<count).map { Float($0) / Float(count - 1) }
            return GammaLUT(red: linear, green: linear, blue: linear, isIdentity: true)
        }

        let gain = rgbGain(forKelvin: kelvin)
        let invGamma = 1.0 / gamma
        var red = [Float](repeating: 0, count: count)
        var green = [Float](repeating: 0, count: count)
        var blue = [Float](repeating: 0, count: count)

        for i in 0..<count {
            let x = Double(i) / Double(count - 1)
            let base = pow(x, invGamma) * brightness
            red[i] = Float(min(max(base * gain.red, 0.0), 1.0))
            green[i] = Float(min(max(base * gain.green, 0.0), 1.0))
            blue[i] = Float(min(max(base * gain.blue, 0.0), 1.0))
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
