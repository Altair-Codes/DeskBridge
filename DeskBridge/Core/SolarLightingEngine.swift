import Foundation

public struct SolarCityPreset: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let latitude: Double
    public let longitude: Double

    public init(name: String, latitude: Double, longitude: Double) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }

    public static let zhengzhou = SolarCityPreset(name: "郑州", latitude: 34.7466, longitude: 113.6253)

    public static let chinaPresets: [SolarCityPreset] = [
        .zhengzhou,
        SolarCityPreset(name: "北京", latitude: 39.9042, longitude: 116.4074),
        SolarCityPreset(name: "上海", latitude: 31.2304, longitude: 121.4737),
        SolarCityPreset(name: "广州", latitude: 23.1291, longitude: 113.2644),
        SolarCityPreset(name: "深圳", latitude: 22.5431, longitude: 114.0579),
        SolarCityPreset(name: "杭州", latitude: 30.2741, longitude: 120.1551),
        SolarCityPreset(name: "成都", latitude: 30.5728, longitude: 104.0668),
        SolarCityPreset(name: "武汉", latitude: 30.5928, longitude: 114.3055),
        SolarCityPreset(name: "西安", latitude: 34.3416, longitude: 108.9398),
        SolarCityPreset(name: "南京", latitude: 32.0603, longitude: 118.7969),
        SolarCityPreset(name: "重庆", latitude: 29.5630, longitude: 106.5516),
        SolarCityPreset(name: "苏州", latitude: 31.2989, longitude: 120.5853),
        SolarCityPreset(name: "长沙", latitude: 28.2282, longitude: 112.9388),
        SolarCityPreset(name: "青岛", latitude: 36.0671, longitude: 120.3826),
        SolarCityPreset(name: "天津", latitude: 39.0842, longitude: 117.2010),
        SolarCityPreset(name: "沈阳", latitude: 41.8057, longitude: 123.4315),
        SolarCityPreset(name: "哈尔滨", latitude: 45.8038, longitude: 126.5350),
        SolarCityPreset(name: "昆明", latitude: 24.8801, longitude: 102.8329),
        SolarCityPreset(name: "乌鲁木齐", latitude: 43.8256, longitude: 87.6168),
        SolarCityPreset(name: "拉萨", latitude: 29.6500, longitude: 91.1000)
    ]
}

public enum SolarDaylightPhase: String, Equatable, Sendable {
    case night
    case dawn
    case daylight
    case goldenHour
    case dusk

    public var title: String {
        switch self {
        case .night: return "夜间天黑"
        case .dawn: return "清晨微亮"
        case .daylight: return "日间光照"
        case .goldenHour: return "傍晚日落前"
        case .dusk: return "黄昏暮光"
        }
    }
}

public struct SolarDaySchedule: Equatable, Sendable {
    public let cityName: String
    public let sunriseMinutes: Double
    public let sunsetMinutes: Double
    public let goldenHourStartMinutes: Double
    public let civilDawnMinutes: Double
    public let civilDuskMinutes: Double
    public let currentMinutes: Double
    public let solarElevationDegrees: Double
    public let phase: SolarDaylightPhase
    /// `0.0` 为纯白天，`1.0` 为完全天黑夜间。
    public let nightBlend: Double

    public var sunriseText: String { Self.formatMinutes(sunriseMinutes) }
    public var sunsetText: String { Self.formatMinutes(sunsetMinutes) }
    public var civilDuskText: String { Self.formatMinutes(civilDuskMinutes) }

    public var summaryText: String {
        "\(cityName) · \(phase.title)（日出 \(sunriseText) / 日落 \(sunsetText) / 天黑 \(civilDuskText)）"
    }

    public static func formatMinutes(_ raw: Double) -> String {
        let total = ((Int(raw.rounded()) % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

public struct SolarLightingTarget: Equatable, Sendable {
    public let suggestedKelvin: Double
    public let suggestedBrightness: Double
    public let maxSafeKelvin: Double
    public let schedule: SolarDaySchedule
}

/// 纯本地 NOAA 太阳位置与日照阶段计算器（零网络依赖）。
public enum SolarLightingEngine {
    public static func schedule(
        for date: Date = Date(),
        location: SolarLocationPreference,
        calendar: Calendar = .current
    ) -> SolarDaySchedule {
        schedule(
            for: date,
            cityName: location.cityName,
            latitude: location.latitude,
            longitude: location.longitude,
            calendar: calendar
        )
    }

    public static func schedule(
        for date: Date = Date(),
        cityName: String,
        latitude rawLat: Double,
        longitude rawLon: Double,
        calendar: Calendar = .current
    ) -> SolarDaySchedule {
        let lat = min(max(rawLat, -89.5), 89.5)
        let lon = min(max(rawLon, -180.0), 180.0)

        let comps = calendar.dateComponents([.year, .hour, .minute, .second], from: date)
        let dayOfYear = calendar.ordinality(of: .day, in: .year, for: date) ?? 180
        let year = comps.year ?? 2026
        let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
        let daysInYear = isLeap ? 366.0 : 365.0

        let tzOffsetMinutes = Double(calendar.timeZone.secondsFromGMT(for: date)) / 60.0
        let currentMinutes = Double(comps.hour ?? 12) * 60.0
            + Double(comps.minute ?? 0)
            + Double(comps.second ?? 0) / 60.0

        let elevation = solarElevation(
            dayOfYear: dayOfYear,
            daysInYear: daysInYear,
            localMinutes: currentMinutes,
            tzOffsetMinutes: tzOffsetMinutes,
            latitude: lat,
            longitude: lon
        )

        let sunrise = solarEventMinutes(
            isSunrise: true,
            zenithDeg: 90.833,
            dayOfYear: dayOfYear,
            daysInYear: daysInYear,
            tzOffsetMinutes: tzOffsetMinutes,
            latitude: lat,
            longitude: lon
        ) ?? (6.5 * 60.0)

        let sunset = solarEventMinutes(
            isSunrise: false,
            zenithDeg: 90.833,
            dayOfYear: dayOfYear,
            daysInYear: daysInYear,
            tzOffsetMinutes: tzOffsetMinutes,
            latitude: lat,
            longitude: lon
        ) ?? (18.5 * 60.0)

        let civilDawn = solarEventMinutes(
            isSunrise: true,
            zenithDeg: 96.0,
            dayOfYear: dayOfYear,
            daysInYear: daysInYear,
            tzOffsetMinutes: tzOffsetMinutes,
            latitude: lat,
            longitude: lon
        ) ?? max(0.0, sunrise - 30.0)

        let civilDusk = solarEventMinutes(
            isSunrise: false,
            zenithDeg: 96.0,
            dayOfYear: dayOfYear,
            daysInYear: daysInYear,
            tzOffsetMinutes: tzOffsetMinutes,
            latitude: lat,
            longitude: lon
        ) ?? min(1439.0, sunset + 30.0)

        let goldenByElevation = solarEventMinutes(
            isSunrise: false,
            zenithDeg: 84.0,
            dayOfYear: dayOfYear,
            daysInYear: daysInYear,
            tzOffsetMinutes: tzOffsetMinutes,
            latitude: lat,
            longitude: lon
        ) ?? (sunset - 40.0)
        let goldenHourStart = min(goldenByElevation, max(sunrise + 60.0, sunset - 35.0))

        let phase: SolarDaylightPhase
        if currentMinutes < civilDawn || currentMinutes >= civilDusk {
            phase = .night
        } else if currentMinutes < sunrise + 25.0 {
            phase = .dawn
        } else if currentMinutes < goldenHourStart {
            phase = .daylight
        } else if currentMinutes < sunset {
            phase = .goldenHour
        } else {
            phase = .dusk
        }

        let nightBlend: Double
        let morningEnd = sunrise + 25.0
        if currentMinutes <= civilDawn || currentMinutes >= civilDusk {
            nightBlend = 1.0
        } else if currentMinutes < morningEnd {
            let t = (currentMinutes - civilDawn) / max(1.0, morningEnd - civilDawn)
            nightBlend = 1.0 - smoothstep(t)
        } else if currentMinutes < goldenHourStart {
            nightBlend = 0.0
        } else {
            let t = (currentMinutes - goldenHourStart) / max(1.0, civilDusk - goldenHourStart)
            nightBlend = smoothstep(t)
        }

        return SolarDaySchedule(
            cityName: cityName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "当前位置" : cityName,
            sunriseMinutes: sunrise,
            sunsetMinutes: sunset,
            goldenHourStartMinutes: goldenHourStart,
            civilDawnMinutes: civilDawn,
            civilDuskMinutes: civilDusk,
            currentMinutes: currentMinutes,
            solarElevationDegrees: elevation,
            phase: phase,
            nightBlend: min(max(nightBlend, 0.0), 1.0)
        )
    }

    public static func lightingTarget(
        for date: Date = Date(),
        location: SolarLocationPreference,
        calendar: Calendar = .current
    ) -> SolarLightingTarget {
        let sched = schedule(for: date, location: location, calendar: calendar)
        let safeNightKelvin = min(max(location.nightTargetKelvin, 3000.0), ColorTemperatureMath.neutralKelvin)
        let suggestedKelvin = ColorTemperatureMath.neutralKelvin + (safeNightKelvin - ColorTemperatureMath.neutralKelvin) * sched.nightBlend
        let suggestedBrightness = 0.74 - 0.34 * sched.nightBlend

        let maxSafeKelvin: Double
        switch sched.phase {
        case .daylight:
            maxSafeKelvin = ColorTemperatureMath.neutralKelvin
        case .dawn, .goldenHour:
            maxSafeKelvin = 6200.0
        case .dusk:
            maxSafeKelvin = 5800.0
        case .night:
            maxSafeKelvin = 5600.0
        }

        return SolarLightingTarget(
            suggestedKelvin: suggestedKelvin,
            suggestedBrightness: suggestedBrightness,
            maxSafeKelvin: maxSafeKelvin,
            schedule: sched
        )
    }

    private static func solarParameters(dayOfYear: Int, daysInYear: Double, utcHour: Double) -> (eqTimeMinutes: Double, declRad: Double) {
        let gamma = (2.0 * Double.pi / daysInYear) * (Double(dayOfYear - 1) + (utcHour - 12.0) / 24.0)
        let eqTime = 229.18 * (
            0.000075
                + 0.001868 * cos(gamma)
                - 0.032077 * sin(gamma)
                - 0.014615 * cos(2.0 * gamma)
                - 0.040849 * sin(2.0 * gamma)
        )
        let decl = 0.006918
            - 0.399912 * cos(gamma)
            + 0.070257 * sin(gamma)
            - 0.006758 * cos(2.0 * gamma)
            + 0.000907 * sin(2.0 * gamma)
            - 0.002697 * cos(3.0 * gamma)
            + 0.001480 * sin(3.0 * gamma)
        return (eqTime, decl)
    }

    private static func solarEventMinutes(
        isSunrise: Bool,
        zenithDeg: Double,
        dayOfYear: Int,
        daysInYear: Double,
        tzOffsetMinutes: Double,
        latitude: Double,
        longitude: Double
    ) -> Double? {
        let latRad = latitude * Double.pi / 180.0
        let zenithRad = zenithDeg * Double.pi / 180.0

        func computeUTCMinutes(utcHour: Double) -> Double? {
            let (eqTime, decl) = solarParameters(dayOfYear: dayOfYear, daysInYear: daysInYear, utcHour: utcHour)
            let denom = cos(latRad) * cos(decl)
            guard abs(denom) > 1e-6 else { return nil }
            let rawCosHA = (cos(zenithRad) / denom) - tan(latRad) * tan(decl)
            if rawCosHA > 1.0 || rawCosHA < -1.0 {
                return nil
            }
            let haDeg = acos(min(max(rawCosHA, -1.0), 1.0)) * 180.0 / Double.pi
            let delta = isSunrise ? (longitude + haDeg) : (longitude - haDeg)
            return 720.0 - 4.0 * delta - eqTime
        }

        // 两轮迭代修正：首轮用 UTC 12 点估算，次轮用估算时刻重算赤纬与均时差
        guard let pass1UTC = computeUTCMinutes(utcHour: 12.0 - longitude / 15.0) else {
            return nil
        }
        let pass2UTC = computeUTCMinutes(utcHour: pass1UTC / 60.0) ?? pass1UTC
        return normalizeMinutes(pass2UTC + tzOffsetMinutes)
    }

    private static func solarElevation(
        dayOfYear: Int,
        daysInYear: Double,
        localMinutes: Double,
        tzOffsetMinutes: Double,
        latitude: Double,
        longitude: Double
    ) -> Double {
        let utcMinutes = localMinutes - tzOffsetMinutes
        let (eqTime, decl) = solarParameters(dayOfYear: dayOfYear, daysInYear: daysInYear, utcHour: utcMinutes / 60.0)
        let trueSolarMinutes = normalizeMinutes(localMinutes + eqTime + 4.0 * longitude - tzOffsetMinutes)
        let haDeg = trueSolarMinutes / 4.0 - 180.0
        let haRad = haDeg * Double.pi / 180.0
        let latRad = latitude * Double.pi / 180.0
        let cosZenith = min(max(sin(latRad) * sin(decl) + cos(latRad) * cos(decl) * cos(haRad), -1.0), 1.0)
        let zenithDeg = acos(cosZenith) * 180.0 / Double.pi
        return 90.0 - zenithDeg
    }

    private static func normalizeMinutes(_ m: Double) -> Double {
        var result = m.truncatingRemainder(dividingBy: 1440.0)
        if result < 0 { result += 1440.0 }
        return result
    }

    private static func smoothstep(_ t: Double) -> Double {
        let c = min(max(t, 0.0), 1.0)
        return c * c * (3.0 - 2.0 * c)
    }
}
