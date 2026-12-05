import CoreGraphics
import Foundation
import IOKit
import IOKit.graphics
import IOKit.i2c

/// 跨架构 DDC/CI 控制器：
/// - Apple Silicon：通过动态解析的 `DCPAVServiceProxy` + `IOAVService` I2C 接口通信；
/// - Intel（含 AMD/Intel GPU 黑苹果）：通过 `IODisplayConnect` → `IOFramebuffer` → `IOFBGetI2CInterfaceCount` / `IOI2CSendRequest` 通信。
final class DDCController {
    private typealias IOAVServiceCreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias IOAVServiceReadI2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias IOAVServiceWriteI2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private final class RetainedIOObject {
        let handle: io_object_t
        init(taking handle: io_object_t) {
            self.handle = handle
        }
        deinit {
            if handle != 0 {
                IOObjectRelease(handle)
            }
        }
    }

    private final class RetainedI2CConnection {
        let connect: IOI2CConnectRef
        init(_ connect: IOI2CConnectRef) {
            self.connect = connect
        }
        deinit {
            IOI2CInterfaceClose(connect, 0)
        }
    }

    private enum ResolvedBackend {
        case appleSilicon(CFTypeRef)
        case intelI2C(RetainedIOObject)
    }

    private struct WriteSlot {
        let displayID: CGDirectDisplayID
        let code: UInt8
        var latestTarget: UInt16
        var lastSentValue: UInt16?
        var lastSentTime: CFAbsoluteTime = 0
        var scheduledWork: DispatchWorkItem?
    }

    private struct ServiceEntry {
        let avService: CFTypeRef
        let productID: UInt32?
        let vendorID: UInt32?
        let serialNumber: UInt32?
        let productName: String?
    }

    private struct IntelI2CEntry {
        let interface: RetainedIOObject
        let productID: UInt32?
        let vendorID: UInt32?
        let serialNumber: UInt32?
    }

    static let vcpBrightness: UInt8 = 0x10
    static let vcpContrast: UInt8 = 0x12
    static let vcpRedGain: UInt8 = 0x16
    static let vcpGreenGain: UInt8 = 0x18
    static let vcpBlueGain: UInt8 = 0x1A
    static let vcpRedBlackLevel: UInt8 = 0x6C
    static let vcpGreenBlackLevel: UInt8 = 0x6E
    static let vcpBlueBlackLevel: UInt8 = 0x70
    static let vcpInputSource: UInt8 = 0x60
    static let vcpPowerMode: UInt8 = 0xD6
    static let vcpFactoryReset: UInt8 = 0x04
    static let vcpColorReset: UInt8 = 0x08

    private static let ddcChipAddress: UInt32 = 0x37
    private static let ddcDataAddress: UInt32 = 0x51
    private static let minWriteInterval: CFAbsoluteTime = 0.018

    private let createWithService: IOAVServiceCreateWithServiceFn?
    private let readI2C: IOAVServiceReadI2CFn?
    private let writeI2C: IOAVServiceWriteI2CFn?
    private let ioQueue = DispatchQueue(label: "com.songh.deskbridge.ddc", qos: .userInteractive)
    private var cachedServices: [CGDirectDisplayID: ResolvedBackend] = [:]
    private var cachedIntelConnections: [CGDirectDisplayID: RetainedI2CConnection] = [:]
    private var writeSlots: [String: WriteSlot] = [:]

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
        #if arch(x86_64)
        return true
        #else
        return (createWithService != nil && readI2C != nil && writeI2C != nil)
        #endif
    }

    func invalidateCache() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            for key in self.writeSlots.keys {
                self.writeSlots[key]?.scheduledWork?.cancel()
            }
            self.writeSlots.removeAll()
            self.cachedIntelConnections.removeAll()
            self.cachedServices.removeAll()
        }
    }

    func cancelPendingWrites() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            for key in self.writeSlots.keys {
                self.writeSlots[key]?.scheduledWork?.cancel()
                self.writeSlots[key]?.scheduledWork = nil
            }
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

    func readMultiVCP(
        displayID: CGDirectDisplayID,
        codes: [UInt8],
        completion: @escaping @Sendable ([UInt8: (current: UInt16, max: UInt16)]) -> Void
    ) {
        ioQueue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion([:]) }
                return
            }
            var values: [UInt8: (current: UInt16, max: UInt16)] = [:]
            for code in codes {
                if let res = self.readVCPSync(displayID: displayID, code: code) {
                    values[code] = res
                }
                usleep(12_000)
            }
            DispatchQueue.main.async {
                completion(values)
            }
        }
    }

    func writeVCPImmediate(displayID: CGDirectDisplayID, code: UInt8, value: UInt16, completion: (@Sendable (Bool) -> Void)? = nil) {
        ioQueue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let ok = self.writeVCPSync(displayID: displayID, code: code, value: value)
            DispatchQueue.main.async {
                completion?(ok)
            }
        }
    }

    /// Leading + Trailing 合并节流调度：用于拖动期间极速单次写入，不丢包、不阻塞、不饿死。
    func writeVCPDebounced(displayID: CGDirectDisplayID, code: UInt8, value: UInt16) {
        let key = "\(displayID)-\(code)"
        ioQueue.async { [weak self] in
            guard let self else { return }
            var slot = self.writeSlots[key] ?? WriteSlot(displayID: displayID, code: code, latestTarget: value)
            if slot.scheduledWork == nil, slot.lastSentValue == value {
                return
            }
            slot.latestTarget = value

            if slot.scheduledWork != nil {
                self.writeSlots[key] = slot
                return
            }

            let elapsed = CFAbsoluteTimeGetCurrent() - slot.lastSentTime
            if elapsed >= Self.minWriteInterval {
                self.writeSlots[key] = slot
                self.flushWriteSlot(key: key)
                return
            }

            let delay = max(0.002, Self.minWriteInterval - elapsed)
            let work = DispatchWorkItem { [weak self] in
                self?.flushWriteSlot(key: key)
            }
            slot.scheduledWork = work
            self.writeSlots[key] = slot
            self.ioQueue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    /// 滑块松手或最终提交时调用：取消排队中旧值并补发稳固确认包，防止显示器固件在高频拖动末尾漏接最后一帧。
    func writeVCPFinal(displayID: CGDirectDisplayID, code: UInt8, value: UInt16) {
        let key = "\(displayID)-\(code)"
        ioQueue.async { [weak self] in
            guard let self else { return }
            var slot = self.writeSlots[key] ?? WriteSlot(displayID: displayID, code: code, latestTarget: value)
            slot.scheduledWork?.cancel()
            slot.scheduledWork = nil
            slot.latestTarget = value

            let ok1 = self.writeVCPSync(displayID: displayID, code: code, value: value)
            usleep(12_000)
            let ok2 = self.writeVCPSync(displayID: displayID, code: code, value: value)
            if ok1 || ok2 {
                slot.lastSentValue = value
            }
            slot.lastSentTime = CFAbsoluteTimeGetCurrent()
            self.writeSlots[key] = slot
        }
    }

    private func flushWriteSlot(key: String) {
        guard var slot = writeSlots[key] else { return }
        slot.scheduledWork = nil
        let target = slot.latestTarget
        if slot.lastSentValue == target {
            writeSlots[key] = slot
            return
        }
        if writeVCPSync(displayID: slot.displayID, code: slot.code, value: target) {
            slot.lastSentValue = target
        }
        slot.lastSentTime = CFAbsoluteTimeGetCurrent()
        writeSlots[key] = slot
    }

    private func readVCPSync(displayID: CGDirectDisplayID, code: UInt8) -> (current: UInt16, max: UInt16)? {
        guard let backend = resolveBackend(for: displayID) else {
            return nil
        }
        switch backend {
        case .appleSilicon(let service):
            return readVCPAppleSilicon(service: service, code: code)
        case .intelI2C(let iface):
            return readVCPIntelI2C(displayID: displayID, interface: iface.handle, code: code)
        }
    }

    private func readVCPAppleSilicon(service: CFTypeRef, code: UInt8) -> (current: UInt16, max: UInt16)? {
        guard let readI2C, let writeI2C else { return nil }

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

            if let parsed = parseVCPReply(reply, expectedCode: code) {
                return parsed
            }
            usleep(25_000)
        }
        return nil
    }

    private func intelConnection(for displayID: CGDirectDisplayID, interface: io_service_t) -> IOI2CConnectRef? {
        if let existing = cachedIntelConnections[displayID] {
            return existing.connect
        }
        var connect: IOI2CConnectRef?
        guard IOI2CInterfaceOpen(interface, 0, &connect) == KERN_SUCCESS, let connect else {
            return nil
        }
        cachedIntelConnections[displayID] = RetainedI2CConnection(connect)
        return connect
    }

    private func readVCPIntelI2C(displayID: CGDirectDisplayID, interface: io_service_t, code: UInt8) -> (current: UInt16, max: UInt16)? {
        var sendBuf: [UInt8] = [0x51, 0x82, 0x01, code, 0x00]
        sendBuf[4] = checksum(chipWriteAddr: 0x6E, dataAddr: UInt8(Self.ddcDataAddress), payload: Array(sendBuf[1..<4]))

        for _ in 0..<3 {
            guard let connect = intelConnection(for: displayID, interface: interface) else {
                return nil
            }
            var reply = [UInt8](repeating: 0, count: 12)
            var req = IOI2CRequest()
            req.commFlags = 0
            req.sendAddress = 0x6E
            req.sendTransactionType = IOOptionBits(kIOI2CSimpleTransactionType)
            req.sendBytes = UInt32(sendBuf.count)
            req.replyAddress = 0x6F
            req.replyTransactionType = IOOptionBits(kIOI2CDDCciReplyTransactionType)
            req.replyBytes = UInt32(reply.count)
            req.minReplyDelay = 40_000_000

            let kr = sendBuf.withUnsafeMutableBytes { sPtr in
                reply.withUnsafeMutableBytes { rPtr in
                    req.sendBuffer = vm_address_t(bitPattern: sPtr.baseAddress)
                    req.replyBuffer = vm_address_t(bitPattern: rPtr.baseAddress)
                    return IOI2CSendRequest(connect, 0, &req)
                }
            }
            if kr == KERN_SUCCESS, req.result == KERN_SUCCESS, let parsed = parseVCPReply(reply, expectedCode: code) {
                return parsed
            }
            if kr != KERN_SUCCESS {
                cachedIntelConnections.removeValue(forKey: displayID)
            }

            // 部分显卡/显示器需要拆分 Simple Write 与 Simple Read 两次独立事务
            guard let retryConnect = intelConnection(for: displayID, interface: interface) else {
                return nil
            }
            var writeReq = IOI2CRequest()
            writeReq.commFlags = 0
            writeReq.sendAddress = 0x6E
            writeReq.sendTransactionType = IOOptionBits(kIOI2CSimpleTransactionType)
            writeReq.sendBytes = UInt32(sendBuf.count)
            writeReq.replyTransactionType = IOOptionBits(kIOI2CNoTransactionType)
            let writeKR = sendBuf.withUnsafeMutableBytes { sPtr in
                writeReq.sendBuffer = vm_address_t(bitPattern: sPtr.baseAddress)
                return IOI2CSendRequest(retryConnect, 0, &writeReq)
            }
            if writeKR == KERN_SUCCESS, writeReq.result == KERN_SUCCESS {
                usleep(40_000)
                reply = [UInt8](repeating: 0, count: 12)
                var readReq = IOI2CRequest()
                readReq.commFlags = 0
                readReq.sendTransactionType = IOOptionBits(kIOI2CNoTransactionType)
                readReq.replyAddress = 0x6F
                readReq.replyTransactionType = IOOptionBits(kIOI2CSimpleTransactionType)
                readReq.replyBytes = UInt32(reply.count)
                let readKR = reply.withUnsafeMutableBytes { rPtr in
                    readReq.replyBuffer = vm_address_t(bitPattern: rPtr.baseAddress)
                    return IOI2CSendRequest(retryConnect, 0, &readReq)
                }
                if readKR == KERN_SUCCESS, readReq.result == KERN_SUCCESS, let parsed = parseVCPReply(reply, expectedCode: code) {
                    return parsed
                }
            } else if writeKR != KERN_SUCCESS {
                cachedIntelConnections.removeValue(forKey: displayID)
            }
            usleep(25_000)
        }
        return nil
    }

    private func parseVCPReply(_ reply: [UInt8], expectedCode code: UInt8) -> (current: UInt16, max: UInt16)? {
        // 标准 DDC/CI VCP 回复格式：[0x6E, 0x88, 0x02, resultCode(0=ok), vcpCode, type, maxHi, maxLo, curHi, curLo, checksum]
        guard reply.count >= 10, reply[2] == 0x02, reply[3] == 0x00, reply[4] == code else {
            return nil
        }
        let maxVal = (UInt16(reply[6]) << 8) | UInt16(reply[7])
        let curVal = (UInt16(reply[8]) << 8) | UInt16(reply[9])
        guard maxVal > 0 else { return nil }
        return (current: min(curVal, maxVal), max: maxVal)
    }

    @discardableResult
    private func writeVCPSync(displayID: CGDirectDisplayID, code: UInt8, value: UInt16) -> Bool {
        guard let backend = resolveBackend(for: displayID) else {
            return false
        }
        switch backend {
        case .appleSilicon(let service):
            return writeVCPAppleSilicon(service: service, code: code, value: value)
        case .intelI2C(let iface):
            return writeVCPIntelI2C(displayID: displayID, interface: iface.handle, code: code, value: value)
        }
    }

    private func writeVCPAppleSilicon(service: CFTypeRef, code: UInt8, value: UInt16) -> Bool {
        guard let writeI2C else { return false }
        let hi = UInt8((value >> 8) & 0xFF)
        let lo = UInt8(value & 0xFF)
        var packet: [UInt8] = [0x84, 0x03, code, hi, lo, 0x00]
        packet[5] = checksum(chipWriteAddr: 0x6E, dataAddr: UInt8(Self.ddcDataAddress), payload: Array(packet[0..<5]))

        for attempt in 0..<2 {
            let status = packet.withUnsafeMutableBytes { buf -> IOReturn in
                guard let base = buf.baseAddress else { return kIOReturnError }
                return writeI2C(service, Self.ddcChipAddress, Self.ddcDataAddress, base, UInt32(buf.count))
            }
            if status == kIOReturnSuccess {
                return true
            }
            if attempt == 0 {
                usleep(6_000)
            }
        }
        return false
    }

    private func writeVCPIntelI2C(displayID: CGDirectDisplayID, interface: io_service_t, code: UInt8, value: UInt16) -> Bool {
        let hi = UInt8((value >> 8) & 0xFF)
        let lo = UInt8(value & 0xFF)
        var sendBuf: [UInt8] = [0x51, 0x84, 0x03, code, hi, lo, 0x00]
        sendBuf[6] = checksum(chipWriteAddr: 0x6E, dataAddr: UInt8(Self.ddcDataAddress), payload: Array(sendBuf[1..<6]))

        for attempt in 0..<2 {
            guard let connect = intelConnection(for: displayID, interface: interface) else {
                return false
            }
            var req = IOI2CRequest()
            req.commFlags = 0
            req.sendAddress = 0x6E
            req.sendTransactionType = IOOptionBits(kIOI2CSimpleTransactionType)
            req.sendBytes = UInt32(sendBuf.count)
            req.replyTransactionType = IOOptionBits(kIOI2CNoTransactionType)

            let kr = sendBuf.withUnsafeMutableBytes { sPtr in
                req.sendBuffer = vm_address_t(bitPattern: sPtr.baseAddress)
                return IOI2CSendRequest(connect, 0, &req)
            }
            if kr == KERN_SUCCESS, req.result == KERN_SUCCESS {
                return true
            }
            // 若缓存的 I2C 连接失效，释放后重开重试一次
            cachedIntelConnections.removeValue(forKey: displayID)
            if attempt == 0 {
                usleep(6_000)
            }
        }
        return false
    }

    private func checksum(chipWriteAddr: UInt8, dataAddr: UInt8, payload: [UInt8]) -> UInt8 {
        var value = chipWriteAddr ^ dataAddr
        for byte in payload {
            value ^= byte
        }
        return value
    }

    private func resolveBackend(for displayID: CGDirectDisplayID) -> ResolvedBackend? {
        if let cached = cachedServices[displayID] {
            return cached
        }
        guard CGDisplayIsBuiltin(displayID) == 0 else { return nil }

        if let avService = resolveAppleSiliconService(for: displayID) {
            let backend = ResolvedBackend.appleSilicon(avService)
            cachedServices[displayID] = backend
            return backend
        }

        if let i2cInterface = resolveIntelI2CInterface(for: displayID) {
            let backend = ResolvedBackend.intelI2C(i2cInterface)
            cachedServices[displayID] = backend
            return backend
        }
        return nil
    }

    private func resolveAppleSiliconService(for displayID: CGDirectDisplayID) -> CFTypeRef? {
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
            return exact.avService
        }

        // 2. 仅有一个外接屏且仅有一个外部 DCPAVServiceProxy 时安全回退
        if countExternalOnlineDisplays() == 1, entries.count == 1 {
            return entries[0].avService
        }
        return nil
    }

    private func resolveIntelI2CInterface(for displayID: CGDirectDisplayID) -> RetainedIOObject? {
        let entries = discoverIntelI2CEntries()
        guard !entries.isEmpty else { return nil }

        let targetVendor = CGDisplayVendorNumber(displayID)
        let targetModel = CGDisplayModelNumber(displayID)
        let targetSerial = CGDisplaySerialNumber(displayID)

        if let exact = entries.first(where: { entry in
            entry.productID == targetModel &&
            (entry.vendorID == nil || entry.vendorID == targetVendor) &&
            (targetSerial == 0 || entry.serialNumber == nil || entry.serialNumber == 0 || entry.serialNumber == targetSerial)
        }) {
            return exact.interface
        }

        if countExternalOnlineDisplays() == 1, entries.count == 1 {
            return entries[0].interface
        }
        return nil
    }

    private func countExternalOnlineDisplays() -> Int {
        var onlineCount: UInt32 = 0
        var online = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetOnlineDisplayList(16, &online, &onlineCount) == .success else { return 0 }
        return online.prefix(Int(onlineCount)).filter {
            CGDisplayIsBuiltin($0) == 0 && CGDisplayVendorNumber($0) != 0x4442
        }.count
    }

    private func discoverIntelI2CEntries() -> [IntelI2CEntry] {
        guard let matching = IOServiceMatching("IODisplayConnect") else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var results: [IntelI2CEntry] = []
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            let info = IODisplayCreateInfoDictionary(service, IOOptionBits(kIODisplayOnlyPreferredName))?.takeRetainedValue() as? [String: Any]
            let vendorID = (info?[kDisplayVendorID] as? NSNumber)?.uint32Value
            let productID = (info?[kDisplayProductID] as? NSNumber)?.uint32Value
            let serial = (info?[kDisplaySerialNumber] as? NSNumber)?.uint32Value

            var framebuffer: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &framebuffer) == KERN_SUCCESS,
                  framebuffer != 0 else {
                continue
            }
            defer { IOObjectRelease(framebuffer) }

            var busCount: IOItemCount = 0
            guard IOFBGetI2CInterfaceCount(framebuffer, &busCount) == KERN_SUCCESS, busCount > 0 else {
                continue
            }
            for bus in 0..<busCount {
                var rawIface: io_service_t = 0
                if IOFBCopyI2CInterfaceForBus(framebuffer, bus, &rawIface) == KERN_SUCCESS, rawIface != 0 {
                    results.append(IntelI2CEntry(
                        interface: RetainedIOObject(taking: rawIface),
                        productID: productID,
                        vendorID: vendorID,
                        serialNumber: serial
                    ))
                }
            }
        }
        return results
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
