import CoreLocation
import Foundation
import Network

enum LocationGeoError: LocalizedError {
    case offline
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .offline:
            return "当前未连接到互联网，暂不启用自动定位；请在上方选择城市预设或手动输入经纬度。"
        case .unavailable(let detail):
            return "无法自动获取当前位置：\(detail)"
        }
    }
}

struct DetectedLocation: Equatable, Sendable {
    let cityName: String
    let latitude: Double
    let longitude: Double
    let sourceLabel: String
}

/// 按需联网自动定位服务：
/// - 未联网时直接拒绝启用自动定位（完全回退本地城市预设 / 手输坐标）；
/// - 联网且用户主动点击校准时，优先尝试系统 `CoreLocation`，若无定位硬件则回退轻量 HTTPS IP 地理定位，绝不后台静默请求。
@MainActor
final class LocationGeoService: NSObject, CLLocationManagerDelegate {
    private var locationManager: CLLocationManager?
    private var locationContinuation: CheckedContinuation<CLLocation?, Never>?
    private var timeoutWorkItem: DispatchWorkItem?

    static func isNetworkAvailable() async -> Bool {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let queue = DispatchQueue(label: "com.songh.deskbridge.netcheck", qos: .utility)
            final class Gate: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false
                func finish(_ value: Bool, monitor: NWPathMonitor, cont: CheckedContinuation<Bool, Never>) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !resumed else { return }
                    resumed = true
                    monitor.cancel()
                    cont.resume(returning: value)
                }
            }
            let gate = Gate()
            monitor.pathUpdateHandler = { path in
                gate.finish(path.status == .satisfied, monitor: monitor, cont: continuation)
            }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 1.2) {
                gate.finish(monitor.currentPath.status == .satisfied, monitor: monitor, cont: continuation)
            }
        }
    }

    func detectCurrentLocation() async throws -> DetectedLocation {
        guard await Self.isNetworkAvailable() else {
            throw LocationGeoError.offline
        }

        if let clLocation = await tryCoreLocation(timeoutSeconds: 4.0) {
            let lat = clLocation.coordinate.latitude
            let lon = clLocation.coordinate.longitude
            if (-90...90).contains(lat), (-180...180).contains(lon) {
                let city = await reverseGeocodeCity(clLocation) ?? nearestPresetCityName(latitude: lat, longitude: lon)
                return DetectedLocation(cityName: city, latitude: lat, longitude: lon, sourceLabel: "系统定位")
            }
        }

        if let ipDetected = try await fetchIPLocation() {
            return ipDetected
        }

        throw LocationGeoError.unavailable("系统定位未授权/无硬件且网络地理接口暂时不可达，请从城市列表选择或手动输入坐标。")
    }

    private func tryCoreLocation(timeoutSeconds: TimeInterval) async -> CLLocation? {
        let status = CLLocationManager().authorizationStatus
        if status == .denied || status == .restricted {
            return nil
        }

        return await withCheckedContinuation { continuation in
            let manager = CLLocationManager()
            self.locationManager = manager
            self.locationContinuation = continuation
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyKilometer

            if status == .notDetermined {
                manager.requestWhenInUseAuthorization()
            }
            manager.startUpdatingLocation()

            let item = DispatchWorkItem { [weak self] in
                self?.finishCoreLocation(with: nil)
            }
            self.timeoutWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds, execute: item)
        }
    }

    private func finishCoreLocation(with location: CLLocation?) {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        locationManager?.stopUpdatingLocation()
        locationManager?.delegate = nil
        locationManager = nil
        if let cont = locationContinuation {
            locationContinuation = nil
            cont.resume(returning: location)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let latest = locations.last
        Task { @MainActor in
            self.finishCoreLocation(with: latest)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.finishCoreLocation(with: nil)
        }
    }

    private func reverseGeocodeCity(_ location: CLLocation) async -> String? {
        let geocoder = CLGeocoder()
        return await withCheckedContinuation { continuation in
            geocoder.reverseGeocodeLocation(location, preferredLocale: Locale(identifier: "zh_CN")) { placemarks, _ in
                let place = placemarks?.first
                let name = place?.locality ?? place?.administrativeArea ?? place?.name
                continuation.resume(returning: name?.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    private func fetchIPLocation() async throws -> DetectedLocation? {
        if let result = try? await queryIPWhoIs() {
            return result
        }
        return try? await queryGeoJS()
    }

    private func queryIPWhoIs() async throws -> DetectedLocation? {
        struct IPWhoIsResponse: Decodable {
            let success: Bool?
            let city: String?
            let region: String?
            let latitude: Double?
            let longitude: Double?
        }

        guard let url = URL(string: "https://ipwho.is/?lang=zh-CN") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5.0
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
        let decoded = try JSONDecoder().decode(IPWhoIsResponse.self, from: data)
        guard decoded.success != false,
              let lat = decoded.latitude, let lon = decoded.longitude,
              (-90...90).contains(lat), (-180...180).contains(lon) else {
            return nil
        }
        let rawCity = (decoded.city?.isEmpty == false ? decoded.city : decoded.region) ?? ""
        let city = rawCity.trimmingCharacters(in: .whitespacesAndNewlines)
        return DetectedLocation(
            cityName: city.isEmpty ? nearestPresetCityName(latitude: lat, longitude: lon) : city,
            latitude: lat,
            longitude: lon,
            sourceLabel: "联网位置校准"
        )
    }

    private func queryGeoJS() async throws -> DetectedLocation? {
        struct GeoJSResponse: Decodable {
            let city: String?
            let region: String?
            let latitude: String?
            let longitude: String?
        }

        guard let url = URL(string: "https://get.geojs.io/v1/ip/geo.json") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5.0
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
        let decoded = try JSONDecoder().decode(GeoJSResponse.self, from: data)
        guard let latStr = decoded.latitude, let lonStr = decoded.longitude,
              let lat = Double(latStr), let lon = Double(lonStr),
              (-90...90).contains(lat), (-180...180).contains(lon) else {
            return nil
        }
        let rawCity = (decoded.city?.isEmpty == false ? decoded.city : decoded.region) ?? ""
        let city = rawCity.trimmingCharacters(in: .whitespacesAndNewlines)
        return DetectedLocation(
            cityName: city.isEmpty ? nearestPresetCityName(latitude: lat, longitude: lon) : city,
            latitude: lat,
            longitude: lon,
            sourceLabel: "联网位置校准"
        )
    }

    private func nearestPresetCityName(latitude: Double, longitude: Double) -> String {
        let nearest = SolarCityPreset.chinaPresets.min { lhs, rhs in
            let d1 = hypot(lhs.latitude - latitude, lhs.longitude - longitude)
            let d2 = hypot(rhs.latitude - latitude, rhs.longitude - longitude)
            return d1 < d2
        }
        if let nearest, hypot(nearest.latitude - latitude, nearest.longitude - longitude) < 1.5 {
            return nearest.name
        }
        return "当前位置"
    }
}
