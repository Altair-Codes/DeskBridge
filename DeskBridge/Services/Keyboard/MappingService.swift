import Foundation

struct HIDMappingError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

/// Operates on a single matching HID event service. No global mapping fallback is allowed.
struct HIDMappingBackend: DeviceMappingBackend, Sendable {
    private let srcKey = "HIDKeyboardModifierMappingSrc"
    private let dstKey = "HIDKeyboardModifierMappingDst"

    private func invoke(_ arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw HIDMappingError(message: "hidutil 执行失败：\(String(decoding: errorData, as: UTF8.self))")
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func matching(_ device: DeviceIdentity) throws -> String {
        let value: [String: Int] = [
            "VendorID": device.vendorID,
            "ProductID": device.productID,
            "LocationID": device.locationID,
            "PrimaryUsagePage": 1,
            "PrimaryUsage": 6
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }

    private func checkedMatching(_ device: DeviceIdentity) throws -> String {
        let match = try matching(device)
        let output = try invoke(["list", "--ndjson", "--matching", match])
        let services = try output.split(whereSeparator: \.isNewline).compactMap { line -> [String: Any]? in
            guard let data = String(line).data(using: .utf8),
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw HIDMappingError(message: "无法解析 HID 服务信息。")
            }
            return object["type"] as? String == "service" ? object : nil
        }
        guard services.count == 1,
              (services[0]["Built-In"] as? Bool) != true,
              let transport = services[0]["Transport"] as? String,
              transport.localizedCaseInsensitiveContains("bluetooth") || (services[0]["Built-In"] as? Bool) == false else {
            throw HIDMappingError(message: "无法确认唯一的外接键盘服务，已停止操作。")
        }
        return match
    }

    func read(device: DeviceIdentity) throws -> [KeyMapping] {
        let match = try checkedMatching(device)
        let output = try invoke(["property", "--matching", match, "--get", "UserKeyMapping"])
        let lines = output.components(separatedBy: .newlines).filter { $0.contains("UserKeyMapping") }
        guard lines.count == 1, let range = output.range(of: "UserKeyMapping") else {
            throw HIDMappingError(message: "无法唯一读取设备映射。")
        }
        let value = String(output[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if value == "(null)" || value.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\n", with: "") == "()" {
            return []
        }
        let regex = try NSRegularExpression(pattern: "\\{([^{}]*)\\}")
        let ns = value as NSString
        let matches = regex.matches(in: value, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            throw HIDMappingError(message: "无法解析已有映射，拒绝修改。")
        }
        let remaining = regex
            .stringByReplacingMatches(in: value, range: NSRange(location: 0, length: ns.length), withTemplate: "")
            .filter { !$0.isWhitespace && $0 != "(" && $0 != ")" && $0 != "," }
        guard remaining.isEmpty else {
            throw HIDMappingError(message: "已有映射包含不支持的数据，拒绝修改。")
        }
        return try matches.map { match in
            let body = ns.substring(with: match.range(at: 1))
            let fields = body.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard fields.count == 2 else { throw HIDMappingError(message: "已有映射字段异常。") }
            var parsed: [String: UInt64] = [:]
            for field in fields {
                let pair = field.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard pair.count == 2,
                      (pair[0] == srcKey || pair[0] == dstKey),
                      let number = UInt64(pair[1]),
                      parsed[pair[0]] == nil else {
                    throw HIDMappingError(message: "无法读取已有映射，拒绝修改。")
                }
                parsed[pair[0]] = number
            }
            guard let source = parsed[srcKey], let destination = parsed[dstKey] else {
                throw HIDMappingError(message: "映射字段不完整。")
            }
            func usage(_ n: UInt64) -> UInt64 {
                (n & 0xffff_ffff_0000_0000) == 0x0000_0007_0000_0000 ? n & 0xffff_ffff : n
            }
            return KeyMapping(source: usage(source), destination: usage(destination))
        }
    }

    func write(device: DeviceIdentity, mappings: [KeyMapping]) throws {
        let match = try checkedMatching(device)
        func full(_ usage: UInt64) -> UInt64 { usage <= 0xffff_ffff ? 0x700000000 | usage : usage }
        let entries = mappings.map { [srcKey: full($0.source), dstKey: full($0.destination)] }
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: ["UserKeyMapping": entries]), as: UTF8.self)
        _ = try invoke(["property", "--matching", match, "--set", payload])
    }
}
