import Foundation

public struct DisplayOverridePath: Equatable, Sendable {
    public let vendorDirectoryName: String
    public let productFileName: String
    public let directoryPath: String
    public let fullPath: String
    public let backupPath: String

    public init(vendorID: UInt32, productID: UInt32, baseDirectory: String = "/Library/Displays/Contents/Resources/Overrides") {
        let vHex = String(format: "%x", vendorID)
        let pHex = String(format: "%x", productID)
        vendorDirectoryName = "DisplayVendorID-\(vHex)"
        productFileName = "DisplayProductID-\(pHex)"
        directoryPath = "\(baseDirectory)/\(vendorDirectoryName)"
        fullPath = "\(directoryPath)/\(productFileName)"
        backupPath = "\(fullPath).deskbridge-backup"
    }
}

public struct DisplayOverrideInspection: Equatable, Sendable {
    public let isDeskBridgeManaged: Bool
    public let logicalResolutions: [CustomLogicalResolution]

    public init(isDeskBridgeManaged: Bool, logicalResolutions: [CustomLogicalResolution]) {
        self.isDeskBridgeManaged = isDeskBridgeManaged
        self.logicalResolutions = logicalResolutions
    }
}

public enum DisplayOverridePlistBuilder {
    public static let managedKey = "DeskBridgeManaged"

    public static func buildPlistData(
        vendorID: UInt32,
        productID: UInt32,
        productName: String,
        nativeWidth: Int,
        nativeHeight: Int,
        logicalResolutions: [CustomLogicalResolution]
    ) throws -> Data {
        var encodedEntries: [Data] = []
        var seen = Set<Data>()

        func appendEntry(_ data: Data) {
            if seen.insert(data).inserted {
                encodedEntries.append(data)
            }
        }

        for res in logicalResolutions {
            guard res.width > 0, res.height > 0 else { continue }
            let bw = UInt32(res.width * 2)
            let bh = UInt32(res.height * 2)
            // Apple Display Override HiDPI 16 字节条目：[backingWidth, backingHeight, 0x00000001, 0x00200000]（大端序）
            appendEntry(encodeWords([bw, bh, 0x00000001, 0x00200000]))
            // 配套逻辑基准 8 字节条目
            appendEntry(encodeWords([UInt32(res.width), UInt32(res.height)]))
        }

        if nativeWidth > 0, nativeHeight > 0 {
            appendEntry(encodeWords([UInt32(nativeWidth), UInt32(nativeHeight)]))
        }

        let plistObject: [String: Any] = [
            "DisplayProductName": productName.isEmpty ? "External Display" : productName,
            "DisplayVendorID": Int(vendorID),
            "DisplayProductID": Int(productID),
            managedKey: true,
            "scale-resolutions": encodedEntries
        ]
        return try PropertyListSerialization.data(fromPropertyList: plistObject, format: .xml, options: 0)
    }

    public static func inspectPlistData(_ data: Data) -> DisplayOverrideInspection? {
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        let managed = (object[managedKey] as? Bool) ?? false
        let rawEntries = (object["scale-resolutions"] as? [Data]) ?? []

        var seen = Set<String>()
        var logicals: [CustomLogicalResolution] = []
        for entry in rawEntries where entry.count == 16 {
            let bw = Int(readUInt32BigEndian(entry, offset: 0))
            let bh = Int(readUInt32BigEndian(entry, offset: 4))
            let flags = readUInt32BigEndian(entry, offset: 8)
            let hiDPIFlag = readUInt32BigEndian(entry, offset: 12)
            if flags == 0x00000001 && hiDPIFlag == 0x00200000 && bw >= 2560 && bh >= 1440 {
                let res = CustomLogicalResolution(width: bw / 2, height: bh / 2)
                if seen.insert(res.id).inserted {
                    logicals.append(res)
                }
            }
        }
        return DisplayOverrideInspection(isDeskBridgeManaged: managed, logicalResolutions: logicals)
    }

    private static func encodeWords(_ words: [UInt32]) -> Data {
        var data = Data(capacity: words.count * 4)
        for word in words {
            var be = word.bigEndian
            withUnsafeBytes(of: &be) { bytes in
                data.append(contentsOf: bytes)
            }
        }
        return data
    }

    private static func readUInt32BigEndian(_ data: Data, offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        let b0 = UInt32(data[offset]) << 24
        let b1 = UInt32(data[offset + 1]) << 16
        let b2 = UInt32(data[offset + 2]) << 8
        let b3 = UInt32(data[offset + 3])
        return b0 | b1 | b2 | b3
    }
}
