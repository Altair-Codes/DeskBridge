import Darwin
import Foundation
import IOKit

private typealias IOHIDEventSystemClientRef = OpaquePointer
private typealias IOHIDServiceClientRef = OpaquePointer
private typealias IOHIDEventRef = OpaquePointer

private final class IOHIDThermalBridge {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> IOHIDEventSystemClientRef?
    private typealias SetMatchingFn = @convention(c) (IOHIDEventSystemClientRef, CFDictionary) -> Int32
    // 动态加载的 Copy 函数返回由调用方接管的 CF 引用。
    private typealias CopyServicesFn = @convention(c) (IOHIDEventSystemClientRef) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (IOHIDServiceClientRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (IOHIDServiceClientRef, Int64, Int32, Int64) -> IOHIDEventRef?
    private typealias GetFloatValueFn = @convention(c) (IOHIDEventRef, Int32) -> Double

    private static let handle: UnsafeMutableRawPointer? = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
    private static let fnCreate: CreateFn? = load("IOHIDEventSystemClientCreate")
    private static let fnSetMatching: SetMatchingFn? = load("IOHIDEventSystemClientSetMatching")
    private static let fnCopyServices: CopyServicesFn? = load("IOHIDEventSystemClientCopyServices")
    private static let fnCopyProperty: CopyPropertyFn? = load("IOHIDServiceClientCopyProperty")
    private static let fnCopyEvent: CopyEventFn? = load("IOHIDServiceClientCopyEvent")
    private static let fnGetFloatValue: GetFloatValueFn? = load("IOHIDEventGetFloatValue")

    private var client: IOHIDEventSystemClientRef?
    private var services: [(object: AnyObject, name: String)] = []
    private var nextDiscoveryAt: TimeInterval = 0

    deinit { reset() }

    func reset() {
        services.removeAll()
        if let client {
            Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(client)).release()
        }
        client = nil
        nextDiscoveryAt = 0
    }

    private static func load<T>(_ symbol: String) -> T? {
        guard let handle, let ptr = dlsym(handle, symbol) else { return nil }
        return unsafeBitCast(ptr, to: T.self)
    }

    private func discoverServices() {
        reset()
        guard let create = Self.fnCreate,
              let setMatching = Self.fnSetMatching,
              let copyServices = Self.fnCopyServices,
              let copyProperty = Self.fnCopyProperty,
              let client = create(kCFAllocatorDefault) else { return }
        self.client = client

        let matching: NSDictionary = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5]
        _ = setMatching(client, matching)
        guard let cfServices = copyServices(client)?.takeRetainedValue() else { return }
        for item in cfServices as NSArray {
            let object = item as AnyObject
            let service = OpaquePointer(Unmanaged.passUnretained(object).toOpaque())
            guard let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String else { continue }
            services.append((object, name))
        }
    }

    func readTemperaturesByProductName(matching prefixes: [String]? = nil) -> [String: [Double]] {
        guard let copyEvent = Self.fnCopyEvent, let getFloatValue = Self.fnGetFloatValue else { return [:] }
        let now = ProcessInfo.processInfo.systemUptime
        if now >= nextDiscoveryAt {
            discoverServices()
            nextDiscoveryAt = now + (services.isEmpty ? 10 : 60)
        }

        var grouped: [String: [Double]] = [:]
        for (object, name) in services {
            if let prefixes, !prefixes.contains(where: { name.localizedCaseInsensitiveContains($0) }) { continue }
            let service = OpaquePointer(Unmanaged.passUnretained(object).toOpaque())
            guard let event = copyEvent(service, 15, 0, 0) else { continue }
            defer { Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(event)).release() }
            let temp = getFloatValue(event, 15 << 16)
            if temp.isFinite, temp > 5.0, temp < 125.0 {
                grouped[name, default: []].append(temp)
            }
        }
        if grouped.isEmpty {
            nextDiscoveryAt = min(nextDiscoveryAt, now + 10)
        }
        return grouped
    }
}

final class TemperatureSensorReader {
    private enum SensorBinding {
        case smcSingle(id: String, name: String, category: ThermalSensorCategory, key: String)
        case smcMean(id: String, name: String, category: ThermalSensorCategory, keys: [String])
        case iohidPrefixMean(id: String, name: String, category: ThermalSensorCategory, prefixes: [String])
        case compositeMean(id: String, name: String, category: ThermalSensorCategory, sourceIDs: [String])

        var identity: (id: String, category: ThermalSensorCategory) {
            switch self {
            case .smcSingle(let id, _, let category, _), .smcMean(let id, _, let category, _),
                 .iohidPrefixMean(let id, _, let category, _), .compositeMean(let id, _, let category, _):
                return (id, category)
            }
        }
    }

    private let hid = IOHIDThermalBridge()
    private var bindings: [SensorBinding] = []
    private var discovered = false

    func resetIOHID() { hid.reset() }

    private func discoverIfNeeded(smc: SMCClient) {
        guard !discovered else { return }
        discovered = true

        let allKeys = Set(smc.enumerateAllKeys())
        let hidTemps = hid.readTemperaturesByProductName()
        let topology = MacHardwareIdentityReader.coreTopology()
        let ssdName = MacHardwareIdentityReader.internalStorageDisplayName()

        var list: [SensorBinding] = []

        func isValidSMCTemp(_ key: String) -> Bool {
            guard allKeys.contains(key),
                  let desc = smc.descriptor(for: key),
                  desc.dataType == "flt " || desc.dataType == "sp78",
                  let val = smc.readNumericValue(key),
                  val > 5.0, val < 125.0 else {
                return false
            }
            return true
        }

        // 1. Airport / Wi-Fi
        if isValidSMCTemp("TW0P") {
            list.append(.smcSingle(id: "smc_TW0P", name: "Airport Proximity", category: .wireless, key: "TW0P"))
        }

        // 2. Battery & Gas Gauge
        let batteryKeys = ["TB0T", "TB1T", "TB2T"].filter(isValidSMCTemp)
        if !batteryKeys.isEmpty {
            list.append(.smcMean(id: "smc_battery", name: "Battery", category: .battery, keys: batteryKeys))
        }
        if hidTemps.keys.contains(where: { $0.localizedCaseInsensitiveContains("gas gauge battery") }) {
            list.append(.iohidPrefixMean(
                id: "hid_battery_gauge",
                name: "Battery Gas Gauge",
                category: .battery,
                prefixes: ["gas gauge battery"]
            ))
        }

        // 3. CPU Cores (Apple Silicon + Intel 回退)
        var cpuCoreBindingIDs: [String] = []

        let eCoreLimit = topology.efficiency > 0 ? topology.efficiency : 8
        let preferredECores = ["Te05", "Te0H", "Te0L", "Te0P", "Te0S", "Te0U", "Te04", "Te0R", "Te0G", "Te0I", "Te0Q", "Te0T", "Te0V"]
        var eKeys = preferredECores.filter(isValidSMCTemp)
        if eKeys.isEmpty {
            eKeys = allKeys.filter { $0.hasPrefix("Te") }.sorted().filter(isValidSMCTemp)
        }
        let selectedEKeys = Array(eKeys.prefix(eCoreLimit))
        for (idx, key) in selectedEKeys.enumerated() {
            let id = "smc_\(key)"
            list.append(.smcSingle(id: id, name: "CPU Efficiency Core \(idx + 1)", category: .cpu, key: key))
            cpuCoreBindingIDs.append(id)
        }

        let pCoreLimit = topology.performance > 0 ? topology.performance : 12
        let preferredPCores = [
            "Tp05", "Tp0D", "Tp0L", "Tp0S", "Tp0V", "Tp0b", "Tp0h", "Tp0n", "Tp0v", "Tp0z",
            "Tp17", "Tp1F", "Tp1J", "Tp1R", "Tp01", "Tp09", "Tp0T", "Tp01"
        ]
        var pKeys: [String] = []
        for k in preferredPCores where isValidSMCTemp(k) && !pKeys.contains(k) {
            pKeys.append(k)
        }
        if pKeys.isEmpty {
            pKeys = allKeys.filter { $0.hasPrefix("Tp") }.sorted().filter(isValidSMCTemp)
        }
        let selectedPKeys = Array(pKeys.prefix(pCoreLimit))
        for (idx, key) in selectedPKeys.enumerated() {
            let id = "smc_\(key)"
            list.append(.smcSingle(id: id, name: "CPU Performance Core \(idx + 1)", category: .cpu, key: key))
            cpuCoreBindingIDs.append(id)
        }

        // Intel CPU Core 回退
        if cpuCoreBindingIDs.isEmpty {
            let intelCPUKeys = ["TC0D", "TC0P", "TCXC", "TC0E", "TC0F", "TC0C", "TC1C", "TC2C", "TC3C"].filter(isValidSMCTemp)
            for key in intelCPUKeys {
                let id = "smc_\(key)"
                let label = key == "TC0P" ? "CPU Proximity" : (key == "TC0D" ? "CPU Die" : "CPU Core (\(key))")
                list.append(.smcSingle(id: id, name: label, category: .cpu, key: key))
                cpuCoreBindingIDs.append(id)
            }
        }

        if !cpuCoreBindingIDs.isEmpty {
            list.append(.compositeMean(
                id: ThermalSensorID.cpuAverage,
                name: "CPU Core Average",
                category: .cpu,
                sourceIDs: cpuCoreBindingIDs
            ))
        } else if isValidSMCTemp("TCMb") {
            list.append(.smcSingle(id: ThermalSensorID.cpuAverage, name: "CPU Core Average", category: .cpu, key: "TCMb"))
        } else if hidTemps.keys.contains(where: { $0.hasPrefix("PMU tdie") }) {
            list.append(.iohidPrefixMean(
                id: ThermalSensorID.cpuAverage,
                name: "CPU Core Average",
                category: .cpu,
                prefixes: ["PMU tdie"]
            ))
        }

        // 4. GPU Clusters
        let preferredGPU = [
            "Tg05", "Tg0D", "Tg0L", "Tg0V", "Tg0T", "Tg0f", "Tg0j", "Tg0v", "Tg13", "Tg1B", "Tg1l", "Tg01"
        ]
        var gpuKeys: [String] = []
        for k in preferredGPU where isValidSMCTemp(k) && !gpuKeys.contains(k) {
            gpuKeys.append(k)
        }
        if gpuKeys.isEmpty {
            gpuKeys = allKeys.filter { $0.hasPrefix("Tg") || $0 == "TG0D" || $0 == "TG0P" }.sorted().filter(isValidSMCTemp)
        }
        let selectedGPUKeys = Array(gpuKeys.prefix(8))
        var gpuBindingIDs: [String] = []
        for (idx, key) in selectedGPUKeys.enumerated() {
            let id = "smc_\(key)"
            list.append(.smcSingle(id: id, name: "GPU Cluster \(idx + 1)", category: .gpu, key: key))
            gpuBindingIDs.append(id)
        }
        if !gpuBindingIDs.isEmpty {
            list.append(.compositeMean(
                id: ThermalSensorID.gpuAverage,
                name: "GPU Clusters Average",
                category: .gpu,
                sourceIDs: gpuBindingIDs
            ))
        }

        // 5. Power Manager & Power Supply
        if hidTemps.keys.contains(where: { $0.hasPrefix("PMU tdie") }) {
            list.append(.iohidPrefixMean(
                id: "hid_pmu_tdie",
                name: "Power Manager Die Average",
                category: .power,
                prefixes: ["PMU tdie"]
            ))
        } else {
            let tpdKeys = allKeys.filter { $0.hasPrefix("TPD") }.sorted().filter(isValidSMCTemp)
            if !tpdKeys.isEmpty {
                list.append(.smcMean(id: "smc_pmu_die", name: "Power Manager Die Average", category: .power, keys: tpdKeys))
            }
        }

        if let psuKey = ["TPSP", "TPMP", "TCHP", "Tp0P", "TM0P"].first(where: isValidSMCTemp) {
            list.append(.smcSingle(id: "smc_\(psuKey)", name: "Power Supply Proximity", category: .power, key: psuKey))
        }

        // 6. Trackpad / Palm Rest
        if isValidSMCTemp("Ts0P") {
            list.append(.smcSingle(id: "smc_Ts0P", name: "Trackpad", category: .enclosure, key: "Ts0P"))
        }
        if isValidSMCTemp("Ts1P") {
            list.append(.smcSingle(id: "smc_Ts1P", name: "Trackpad Actuator", category: .enclosure, key: "Ts1P"))
        }

        // 7. SSD / NAND Storage
        if hidTemps.keys.contains(where: { $0.localizedCaseInsensitiveContains("NAND CH0") }) {
            list.append(.iohidPrefixMean(
                id: "hid_ssd",
                name: ssdName,
                category: .storage,
                prefixes: ["NAND CH0"]
            ))
        } else if let ssdKey = ["TH0a", "TH0b", "TH0x", "TH0A", "TH0B", "TN0n"].first(where: isValidSMCTemp) {
            list.append(.smcSingle(id: "smc_\(ssdKey)", name: ssdName, category: .storage, key: ssdKey))
        }

        bindings = list
    }

    func readAll(smc: SMCClient) -> [TemperatureSensorReading] {
        discoverIfNeeded(smc: smc)
        return sortReadings(read(bindings, smc: smc))
    }

    func readForControl(smc: SMCClient, sensorIDs: Set<String>) -> [TemperatureSensorReading] {
        discoverIfNeeded(smc: smc)
        var requiredIDs = sensorIDs
        for case let .compositeMean(id, _, category, sources) in bindings
            where category == .cpu || sensorIDs.contains(id) {
            requiredIDs.formUnion(sources)
        }
        let requiredBindings = bindings.filter { binding in
            let (id, category) = binding.identity
            return category == .cpu || requiredIDs.contains(id)
        }
        return read(requiredBindings, smc: smc)
    }

    private func read(_ bindings: [SensorBinding], smc: SMCClient) -> [TemperatureSensorReading] {
        let hidPrefixes = bindings.flatMap { binding -> [String] in
            if case .iohidPrefixMean(_, _, _, let prefixes) = binding { return prefixes }
            return []
        }
        let hidTemps = hidPrefixes.isEmpty ? [:] : hid.readTemperaturesByProductName(matching: hidPrefixes)

        var valueByID: [String: Double] = [:]
        var readings: [TemperatureSensorReading] = []

        for binding in bindings {
            switch binding {
            case .smcSingle(let id, let name, let category, let key):
                guard let val = smc.readNumericValue(key), val > 5.0, val < 125.0 else { continue }
                valueByID[id] = val
                readings.append(TemperatureSensorReading(id: id, name: name, category: category, temperatureC: val, isSynthetic: false))

            case .smcMean(let id, let name, let category, let keys):
                let vals = keys.compactMap { smc.readNumericValue($0) }.filter { $0 > 5.0 && $0 < 125.0 }
                guard !vals.isEmpty else { continue }
                let mean = vals.reduce(0, +) / Double(vals.count)
                valueByID[id] = mean
                readings.append(TemperatureSensorReading(id: id, name: name, category: category, temperatureC: mean, isSynthetic: true))

            case .iohidPrefixMean(let id, let name, let category, let prefixes):
                var vals: [Double] = []
                for (prod, temps) in hidTemps {
                    if prefixes.contains(where: { prod.localizedCaseInsensitiveContains($0) }) {
                        vals.append(contentsOf: temps)
                    }
                }
                guard !vals.isEmpty else { continue }
                let mean = vals.reduce(0, +) / Double(vals.count)
                valueByID[id] = mean
                readings.append(TemperatureSensorReading(id: id, name: name, category: category, temperatureC: mean, isSynthetic: false))

            case .compositeMean:
                break
            }
        }

        // 第二遍填充合成平均值，并把 CPU Core Average / GPU Clusters Average 放到自然展示位置
        for binding in bindings {
            if case .compositeMean(let id, let name, let category, let sourceIDs) = binding {
                let vals = sourceIDs.compactMap { valueByID[$0] }
                guard !vals.isEmpty else { continue }
                let mean = vals.reduce(0, +) / Double(vals.count)
                valueByID[id] = mean
                readings.append(TemperatureSensorReading(id: id, name: name, category: category, temperatureC: mean, isSynthetic: true))
            }
        }

        return readings
    }

    private func sortReadings(_ readings: [TemperatureSensorReading]) -> [TemperatureSensorReading] {
        let rank: [ThermalSensorCategory: Int] = [
            .wireless: 0,
            .battery: 1,
            .cpu: 2,
            .gpu: 3,
            .power: 4,
            .enclosure: 5,
            .other: 6,
            .storage: 7
        ]
        return readings.sorted { lhs, rhs in
            let lr = rank[lhs.category] ?? 99
            let rr = rank[rhs.category] ?? 99
            if lr != rr { return lr < rr }
            // 合成均值置顶（CPU Core Average 在单核前），GPU Clusters Average 放在 GPU 组最后（参考图一）
            if lhs.category == .cpu, lhs.isSynthetic != rhs.isSynthetic {
                return lhs.isSynthetic
            }
            if lhs.category == .gpu, lhs.isSynthetic != rhs.isSynthetic {
                return !lhs.isSynthetic
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}
