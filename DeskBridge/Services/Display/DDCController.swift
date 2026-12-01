import CoreGraphics
import Foundation
import IOKit

/// Apple Silicon DDC/CI 控制器（基于动态解析的 IOAVService I2C 接口，不依赖私有链接符号）
final class DDCController {
    private typealias IOAVServiceCreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias IOAVServiceReadI2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias IOAVServiceWriteI2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private struct ServiceEntry {
        let avService: CFTypeRef
        let productID: UInt32?
        let vendorID: UInt32?
        let serialNumber: UInt32?
        let productName: String?
    }

    static let vcpBrightness: UInt8 = 0x10
    static let vcpContrast: UInt8 = 0x12

    private static let ddcChipAddress: UInt32 = 0x37
    private static let ddcDataAddress: UInt32 = 0x51

    private let createWithService: IOAVServiceCreateWithServiceFn?
    private let readI2C: IOAVServiceReadI2CFn?
    private let writeI2C: IOAVServiceWriteI2CFn?
    private let ioQueue = DispatchQueue(label: "com.songh.deskbridge.ddc", qos: .utility)
    private var cachedServices: [CGDirectDisplayID: CFTypeRef] = [:]
    private var pendingWrites: [String: DispatchWorkItem] = [:]

    init() {
        if let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) {
            createWithService = unsafeBitCast(dlsym(handle, "IOAVServiceCreateWithService"), to: IOAVServiceCreateWithServiceFn?.self)
            readI2C = unsafeBitCast(dlsym(handle, "IOAVServiceReadI2C"), to: IOAVServiceReadI2CFn?.self)
            writeI2C = unsafeBitCast(dlsym(handle, "IOAVServiceWriteI2C"), to: IOAVServiceWriteI2CFn?.self)
        } else {
            createWithService = nil
            readI2C = nil
            writeI2C = nil
        }
    }

    var isAvailable: Bool {
        createWithService != nil && readI2C != nil && writeI2C != nil
    }

    func invalidateCache() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            for work in self.pendingWrites.values {
                work.cancel()
            }
            self.pendingWrites.removeAll()
            self.cachedServices.removeAll()
        }
    }

    func cancelPendingWrites() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            for work in self.pendingWrites.values {
                work.cancel()
            }
            self.pendingWrites.removeAll()
        }
    }

    func readVCP(displayID: CGDirectDisplayID, code: UInt8, completion: @escaping @Sendable ((current: UInt16, max: UInt16)?) -> Void) {
        ioQueue.async { [weak self] in
            guard let self else {
                completion(nil)
                return
            }
            let result = self.readVCPSync(displayID: displayID, code: code)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    func writeVCPDebounced(displayID: CGDirectDisplayID, code: UInt8, value: UInt16) {
        let key = "\(displayID)-\(code)"
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.pendingWrites[key]?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                _ = self.writeVCPSync(displayID: displayID, code: code, value: value)
                self.pendingWrites.removeValue(forKey: key)
            }
            self.pendingWrites[key] = work
            self.ioQueue.asyncAfter(deadline: .now() + 0.06, execute: work)
        }
    }

    private func readVCPSync(displayID: CGDirectDisplayID, code: UInt8) -> (current: UInt16, max: UInt16)? {
        guard let readI2C, let writeI2C, let service = resolveService(for: displayID) else {
            return nil
        }

        var packet: [UInt8] = [0x82, 0x01, code, 0x00]
        packet[3] = checksum(chipWriteAddr: 0x6E, dataAddr: UInt8(Self.ddcDataAddress), payload: Array(packet[0..<3]))

        for _ in 0..<3 {
            let writeStatus = packet.withUnsafeMutableBytes { buf -> IOReturn in
                guard let base = buf.baseAddress else { return kIOReturnError }
                return writeI2C(service, Self.ddcChipAddress, Self.ddcDataAddress, base, UInt32(buf.count))
            }
            guard writeStatus == kIOReturnSuccess else {
                usleep(25_000)
                continue
            }

            usleep(40_000)

            var reply = [UInt8](repeating: 0, count: 12)
            let readStatus = reply.withUnsafeMutableBytes { buf -> IOReturn in
                guard let base = buf.baseAddress else { return kIOReturnError }
                return readI2C(service, Self.ddcChipAddress, Self.ddcDataAddress, base, UInt32(buf.count))
            }
            guard readStatus == kIOReturnSuccess else {
                usleep(25_000)
                continue
            }

            // 标准 DDC/CI VCP 回复格式：[0x6E, 0x88, 0x02, resultCode(0=ok), vcpCode, type, maxHi, maxLo, curHi, curLo, checksum]
            if reply[2] == 0x02, reply[3] == 0x00, reply[4] == code {
                let maxVal = (UInt16(reply[6]) << 8) | UInt16(reply[7])
                let curVal = (UInt16(reply[8]) << 8) | UInt16(reply[9])
                if maxVal > 0 {
                    return (current: min(curVal, maxVal), max: maxVal)
                }
            }
            usleep(25_000)
        }
        return nil
    }

    @discardableResult
    private func writeVCPSync(displayID: CGDirectDisplayID, code: UInt8, value: UInt16) -> Bool {
        guard let writeI2C, let service = resolveService(for: displayID) else {
            return false
        }
        let hi = UInt8((value >> 8) & 0xFF)
        let lo = UInt8(value & 0xFF)
        var packet: [UInt8] = [0x84, 0x03, code, hi, lo, 0x00]
        packet[5] = checksum(chipWriteAddr: 0x6E, dataAddr: UInt8(Self.ddcDataAddress), payload: Array(packet[0..<5]))

        var succeeded = false
        for attempt in 0..<2 {
            let status = packet.withUnsafeMutableBytes { buf -> IOReturn in
                guard let base = buf.baseAddress else { return kIOReturnError }
                return writeI2C(service, Self.ddcChipAddress, Self.ddcDataAddress, base, UInt32(buf.count))
            }
            if status == kIOReturnSuccess {
                succeeded = true
            }
            if attempt == 0 {
                usleep(10_000)
            }
        }
        return succeeded
    }

    private func checksum(chipWriteAddr: UInt8, dataAddr: UInt8, payload: [UInt8]) -> UInt8 {
        var value = chipWriteAddr ^ dataAddr
        for byte in payload {
            value ^= byte
        }
        return value
    }

    private func resolveService(for displayID: CGDirectDisplayID) -> CFTypeRef? {
        if let cached = cachedServices[displayID] {
            return cached
        }
        guard CGDisplayIsBuiltin(displayID) == 0 else { return nil }

        let entries = discoverExternalAVServices()
        guard !entries.isEmpty else { return nil }

        let targetVendor = CGDisplayVendorNumber(displayID)
        let targetModel = CGDisplayModelNumber(displayID)
        let targetSerial = CGDisplaySerialNumber(displayID)

        // 1. 优先精确匹配 ProductID + VendorID (+ SerialNumber)
        if let exact = entries.first(where: { entry in
            entry.productID == targetModel &&
            (entry.vendorID == nil || entry.vendorID == targetVendor) &&
            (targetSerial == 0 || entry.serialNumber == nil || entry.serialNumber == 0 || entry.serialNumber == targetSerial)
        }) {
            cachedServices[displayID] = exact.avService
            return exact.avService
        }

        // 2. 仅有一个外接屏且仅有一个外部 DCPAVServiceProxy 时安全回退
        var onlineCount: UInt32 = 0
        var online = [CGDirectDisplayID](repeating: 0, count: 16)
        if CGGetOnlineDisplayList(16, &online, &onlineCount) == .success {
            let externalOnline = online.prefix(Int(onlineCount)).filter {
                CGDisplayIsBuiltin($0) == 0 && CGDisplayVendorNumber($0) != 0x4442
            }
            if externalOnline.count == 1, entries.count == 1 {
                cachedServices[displayID] = entries[0].avService
                return entries[0].avService
            }
        }
        return nil
    }

    private func discoverExternalAVServices() -> [ServiceEntry] {
        guard let createWithService,
              let matching = IOServiceMatching("DCPAVServiceProxy") else {
            return []
        }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var results: [ServiceEntry] = []
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            let location = IORegistryEntryCreateCFProperty(service, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            guard location == "External" else { continue }
            guard let avService = createWithService(kCFAllocatorDefault, service)?.takeRetainedValue() else { continue }

            let attrs = findDisplayAttributes(startingAt: service)
            results.append(ServiceEntry(
                avService: avService,
                productID: attrs.productID,
                vendorID: attrs.vendorID,
                serialNumber: attrs.serialNumber,
                productName: attrs.productName
            ))
        }
        return results
    }

    private func findDisplayAttributes(startingAt entry: io_registry_entry_t) -> (productID: UInt32?, vendorID: UInt32?, serialNumber: UInt32?, productName: String?) {
        var current: io_registry_entry_t = entry
        IOObjectRetain(current)
        defer { IOObjectRelease(current) }

        for _ in 0..<8 {
            if let prop = IORegistryEntryCreateCFProperty(current, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let productAttrs = prop["ProductAttributes"] as? [String: Any] {
                let productID = (productAttrs["ProductID"] as? NSNumber)?.uint32Value
                let vendorID = (productAttrs["LegacyManufacturerID"] as? NSNumber)?.uint32Value
                let serial = (productAttrs["SerialNumber"] as? NSNumber)?.uint32Value
                let name = productAttrs["ProductName"] as? String
                return (productID, vendorID, serial, name)
            }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS, parent != 0 else {
                break
            }
            IOObjectRelease(current)
            current = parent
        }
        return (nil, nil, nil, nil)
    }
}
