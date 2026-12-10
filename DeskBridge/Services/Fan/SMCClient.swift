import Darwin
import Foundation
import IOKit

struct SMCKeyDescriptor: Equatable, Sendable {
    let key: String
    let dataSize: UInt32
    let dataType: String
    let dataAttributes: UInt8
}

struct SMCReadSample: Equatable, Sendable {
    let key: String
    let dataType: String
    let bytes: [UInt8]

    var numericValue: Double? {
        FanControlCurveMath.parseSMCFloatValue(type: dataType, bytes: bytes)
    }
}

enum MacHardwareIdentityReader {
    static func modelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        if sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 {
            return String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    static func productName() -> String {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != MACH_PORT_NULL else { return "" }
        defer { IOObjectRelease(entry) }

        if let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data {
            let trimmed = data.prefix { $0 != 0 }
            return String(decoding: trimmed, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let str = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
            return str.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    static func internalStorageDisplayName() -> String {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDevice"), &iterator) == KERN_SUCCESS else {
            return "Internal SSD"
        }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != MACH_PORT_NULL {
            defer { IOObjectRelease(service) }
            guard let chars = IORegistryEntryCreateCFProperty(service, "Device Characteristics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                  let medium = chars["Medium Type"] as? String,
                  medium.localizedCaseInsensitiveContains("Solid State"),
                  let product = chars["Product Name"] as? String else {
                continue
            }
            let trimmed = product.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed != "Disk Image" {
                return trimmed
            }
        }
        return "APPLE SSD"
    }

    static func coreTopology() -> (performance: Int, efficiency: Int) {
        let pCount = sysctlInt("hw.perflevel0.physicalcpu")
        let eCount = sysctlInt("hw.perflevel1.physicalcpu")
        return (pCount, eCount)
    }

    private static func sysctlInt(_ name: String) -> Int {
        var val: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname(name, &val, &size, nil, 0) == 0 {
            return max(0, Int(val))
        }
        return 0
    }
}

final class SMCClient {
    private static let structSize = 80
    private static let kernelIndexSMC: UInt32 = 2
    private static let cmdReadBytes: UInt8 = 5
    private static let cmdGetKeyFromIndex: UInt8 = 8
    private static let cmdGetKeyInfo: UInt8 = 9

    private var connection: io_connect_t = 0
    private var cachedKeyInfo: [String: SMCKeyDescriptor] = [:]

    init() {
        _ = openIfNeeded()
    }

    deinit {
        close()
    }

    func close() {
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
    }

    private func openIfNeeded() -> Bool {
        if connection != 0 {
            return true
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        let kr = IOServiceOpen(service, mach_task_self_, 0, &connection)
        if kr != KERN_SUCCESS {
            connection = 0
            return false
        }
        return true
    }

    private func callSMC(_ input: [UInt8]) -> (kern_return_t, [UInt8]) {
        guard openIfNeeded() else { return (kIOReturnNotOpen, []) }
        var output = [UInt8](repeating: 0, count: Self.structSize)
        var outSize = Self.structSize
        let kr = input.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                IOConnectCallStructMethod(
                    connection,
                    Self.kernelIndexSMC,
                    inPtr.baseAddress!,
                    Self.structSize,
                    outPtr.baseAddress!,
                    &outSize
                )
            }
        }
        if kr != KERN_SUCCESS {
            close()
        }
        return (kr, output)
    }

    func descriptor(for key: String) -> SMCKeyDescriptor? {
        if let cached = cachedKeyInfo[key] {
            return cached
        }
        var input = [UInt8](repeating: 0, count: Self.structSize)
        Self.storeU32LE(&input, 0, Self.fourCC(key))
        input[42] = Self.cmdGetKeyInfo

        let (kr, output) = callSMC(input)
        guard kr == KERN_SUCCESS, output.count == Self.structSize, output[40] == 0 else {
            return nil
        }

        let dataSize = Self.loadU32LE(output, 28)
        let dataType = Self.fromFourCC(Self.loadU32LE(output, 32))
        let attrs = output[36]
        guard dataSize > 0, dataSize <= 32 else { return nil }

        let desc = SMCKeyDescriptor(key: key, dataSize: dataSize, dataType: dataType, dataAttributes: attrs)
        cachedKeyInfo[key] = desc
        return desc
    }

    func readSample(for key: String) -> SMCReadSample? {
        guard let desc = descriptor(for: key) else { return nil }
        var input = [UInt8](repeating: 0, count: Self.structSize)
        Self.storeU32LE(&input, 0, Self.fourCC(key))
        Self.storeU32LE(&input, 28, desc.dataSize)
        input[42] = Self.cmdReadBytes

        let (kr, output) = callSMC(input)
        guard kr == KERN_SUCCESS, output.count == Self.structSize, output[40] == 0 else {
            return nil
        }
        let end = min(Self.structSize, 48 + Int(desc.dataSize))
        let bytes = Array(output[48..<end])
        return SMCReadSample(key: key, dataType: desc.dataType, bytes: bytes)
    }

    func readNumericValue(_ key: String) -> Double? {
        readSample(for: key)?.numericValue
    }

    func enumerateAllKeys() -> [String] {
        guard let countVal = readNumericValue("#KEY") else { return [] }
        let total = max(0, min(Int(countVal.rounded()), 8192))
        var keys: [String] = []
        keys.reserveCapacity(total)

        for idx in 0..<total {
            var input = [UInt8](repeating: 0, count: Self.structSize)
            input[42] = Self.cmdGetKeyFromIndex
            Self.storeU32LE(&input, 44, UInt32(idx))
            let (kr, output) = callSMC(input)
            if kr == KERN_SUCCESS, output.count == Self.structSize, output[40] == 0 {
                let name = Self.fromFourCC(Self.loadU32LE(output, 0))
                keys.append(name)
            }
        }
        return keys
    }

    func readFanCount() -> Int {
        guard let val = readNumericValue("FNum") else { return 0 }
        return max(0, min(Int(val.rounded()), 16))
    }

    func readFans() -> [FanHardwareReading] {
        let count = readFanCount()
        guard count > 0 else { return [] }

        let legacyManualMask = Int((readNumericValue("FS! ") ?? 0).rounded())
        var result: [FanHardwareReading] = []
        result.reserveCapacity(count)

        for index in 0..<count {
            let prefix = fanPrefix(index)
            let actual = readNumericValue("\(prefix)Ac") ?? 0
            let minRPM = readNumericValue("\(prefix)Mn") ?? 0
            let maxRPM = max(minRPM, readNumericValue("\(prefix)Mx") ?? minRPM)
            let target = readNumericValue("\(prefix)Tg") ?? actual

            let manual: Bool
            if let md = readNumericValue("\(prefix)Md") {
                manual = Int(md.rounded()) == 1
            } else {
                manual = (legacyManualMask & (1 << index)) != 0
            }

            let name = readFanName(index: index, totalFans: count)
            result.append(
                FanHardwareReading(
                    index: index,
                    name: name,
                    currentRPM: actual,
                    minRPM: minRPM,
                    maxRPM: maxRPM,
                    targetRPM: target,
                    isHardwareManual: manual
                )
            )
        }
        return result
    }

    private func readFanName(index: Int, totalFans: Int) -> String {
        let prefix = fanPrefix(index)
        if let sample = readSample(for: "\(prefix)ID"), sample.bytes.count >= 16 {
            let nameBytes = sample.bytes.dropFirst(4).prefix { $0 != 0 }
            let raw = String(decoding: nameBytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                return raw
            }
        }
        if totalFans == 2 {
            return index == 0 ? "Left side" : "Right side"
        }
        if totalFans == 1 {
            return "Main Fan"
        }
        return "Fan #\(index + 1)"
    }

    private func fanPrefix(_ index: Int) -> String {
        let hexChar = index < 10 ? "\(index)" : String(UnicodeScalar(55 + index)!)
        return "F\(hexChar)"
    }

    private static func fourCC(_ s: String) -> UInt32 {
        var result: UInt32 = 0
        for byte in s.utf8.prefix(4) {
            result = (result << 8) | UInt32(byte)
        }
        return result
    }

    private static func fromFourCC(_ value: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }

    private static func storeU32LE(_ buffer: inout [UInt8], _ offset: Int, _ value: UInt32) {
        buffer[offset] = UInt8(value & 0xff)
        buffer[offset + 1] = UInt8((value >> 8) & 0xff)
        buffer[offset + 2] = UInt8((value >> 16) & 0xff)
        buffer[offset + 3] = UInt8((value >> 24) & 0xff)
    }

    private static func loadU32LE(_ buffer: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(buffer[offset])
            | (UInt32(buffer[offset + 1]) << 8)
            | (UInt32(buffer[offset + 2]) << 16)
            | (UInt32(buffer[offset + 3]) << 24)
    }
}
