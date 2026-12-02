import Foundation

public struct DisplayOverridePath: Equatable, Sendable {
    public let vendorDirectoryName: String
    public let productFileName: String
    public let directoryPath: String
    public let fullPath: String
    /// 旧版遗留在系统目录内的备份路径（安装或卸载时顺带清理）
    public let legacyInPlaceBackupPath: String

    public init(vendorID: UInt32, productID: UInt32, baseDirectory: String = "/Library/Displays/Contents/Resources/Overrides") {
        let vHex = String(format: "%x", vendorID)
        let pHex = String(format: "%x", productID)
        vendorDirectoryName = "DisplayVendorID-\(vHex)"
        productFileName = "DisplayProductID-\(pHex)"
        directoryPath = "\(baseDirectory)/\(vendorDirectoryName)"
        fullPath = "\(directoryPath)/\(productFileName)"
        legacyInPlaceBackupPath = "\(fullPath).deskbridge-backup"
    }
}

public struct DisplayOverrideInspection: Equatable, Sendable {
    /// 是否包含完整成对的 8 字节同尺寸渲染缓冲伴随声明（旧版 v1.0.1/v1.0.2 缺少该伴随条目会导致 WindowServer 静默丢弃全部 HiDPI 模式）
    public let hasValidBackingCompanions: Bool
    /// 是否带有旧版非标准顶层标记键
    public let hasLegacyCustomKey: Bool
    public let logicalResolutions: [CustomLogicalResolution]

    public var isReadyAndValid: Bool {
        !logicalResolutions.isEmpty && hasValidBackingCompanions && !hasLegacyCustomKey
    }

    public init(
        hasValidBackingCompanions: Bool,
        hasLegacyCustomKey: Bool,
        logicalResolutions: [CustomLogicalResolution]
    ) {
        self.hasValidBackingCompanions = hasValidBackingCompanions
        self.hasLegacyCustomKey = hasLegacyCustomKey
        self.logicalResolutions = logicalResolutions
    }
}

public enum DisplayOverridePlistBuilder {
    public static let legacyManagedKey = "DeskBridgeManaged"
    /// 与 BetterDisplay 实机样本一致的 16 字节 HiDPI 标记字与标志位
    public static let hiDPIMarker: UInt32 = 0x0000_0009
    public static let hiDPIFlag: UInt32 = 0x0020_0000

    /// 生成标准 macOS Display Override XML Plist：
    /// - 路径名使用小写无前导零十六进制，Plist 内 `DisplayVendorID` / `DisplayProductID` 使用十进制整数，不写入非标准顶层键；
    /// - 每一项 16 字节 HiDPI 条目 `[bw, bh, 0x9, 0x00200000]` 均严格配对一条同尺寸 8 字节缓冲声明 `[bw, bh]`（实测缺少该 8 字节缓冲伴随条目时 Apple Silicon WindowServer 会丢弃全部 HiDPI 档位）。
    public static func buildPlistData(
        vendorID: UInt32,
        productID: UInt32,
        productName: String,
        nativeWidth: Int,
        nativeHeight: Int,
        logicalResolutions: [CustomLogicalResolution]
    ) throws -> Data {
        let normalized = logicalResolutions
            .filter { $0.width > 0 && $0.height > 0 }
            .sorted { lhs, rhs in
                let la = lhs.width * lhs.height
                let ra = rhs.width * rhs.height
                if la != ra { return la > ra }
                return lhs.width > rhs.width
            }

        var encodedEntries: [Data] = []
        var seen = Set<Data>()

        func appendEntry(_ data: Data) {
            if seen.insert(data).inserted {
                encodedEntries.append(data)
            }
        }

        // 1. 16 字节 HiDPI 声明 + 同尺寸 8 字节渲染缓冲伴随声明（成对写入）
        for res in normalized {
            let bw = UInt32(res.width * 2)
            let bh = UInt32(res.height * 2)
            appendEntry(encodeWords([bw, bh, hiDPIMarker, hiDPIFlag]))
            appendEntry(encodeWords([bw, bh]))
        }

        // 2. 保底声明物理原生 1× 分辨率
        if nativeWidth > 0, nativeHeight > 0 {
            appendEntry(encodeWords([UInt32(nativeWidth), UInt32(nativeHeight)]))
        }

        var plistObject: [String: Any] = [
            "DisplayVendorID": Int(vendorID),
            "DisplayProductID": Int(productID),
            "scale-resolutions": encodedEntries
        ]
        let trimmedName = productName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            plistObject["DisplayProductName"] = trimmedName
        }

        return try PropertyListSerialization.data(fromPropertyList: plistObject, format: .xml, options: 0)
    }

    public static func inspectPlistData(_ data: Data) -> DisplayOverrideInspection? {
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        let hasLegacyKey = object[legacyManagedKey] != nil
        let rawEntries = (object["scale-resolutions"] as? [Data]) ?? []

        var eightBytePairs = Set<String>()
        var hiDPIBackings: [(bw: Int, bh: Int)] = []
        var seenLogicals = Set<String>()
        var logicals: [CustomLogicalResolution] = []

        for entry in rawEntries {
            if entry.count == 8 {
                let w = Int(readUInt32BigEndian(entry, offset: 0))
                let h = Int(readUInt32BigEndian(entry, offset: 4))
                if w > 0, h > 0 {
                    eightBytePairs.insert("\(w)x\(h)")
                }
            } else if entry.count >= 16 {
                let bw = Int(readUInt32BigEndian(entry, offset: 0))
                let bh = Int(readUInt32BigEndian(entry, offset: 4))
                let flags = readUInt32BigEndian(entry, offset: 12)
                if (flags & hiDPIFlag) != 0, bw >= 1280, bh >= 960 {
                    hiDPIBackings.append((bw, bh))
                    let res = CustomLogicalResolution(width: bw / 2, height: bh / 2)
                    if seenLogicals.insert(res.id).inserted {
                        logicals.append(res)
                    }
                }
            }
        }

        let allPaired = !hiDPIBackings.isEmpty && hiDPIBackings.allSatisfy { pair in
            eightBytePairs.contains("\(pair.bw)x\(pair.bh)")
        }

        return DisplayOverrideInspection(
            hasValidBackingCompanions: allPaired,
            hasLegacyCustomKey: hasLegacyKey,
            logicalResolutions: logicals
        )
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
