import Foundation

enum DisplayOverrideStatus: Equatable, Sendable {
    case notInstalled
    case installedByDeskBridge([CustomLogicalResolution])
    case installedExternally

    var isInstalledByDeskBridge: Bool {
        if case .installedByDeskBridge = self { return true }
        return false
    }
}

final class NativeHiDPIOverrideService {
    enum OverrideError: LocalizedError {
        case invalidDisplayIdentity
        case userCancelledOrDenied(String)

        var errorDescription: String? {
            switch self {
            case .invalidDisplayIdentity:
                return "当前显示器缺少有效的 Vendor/Product 标识，无法写入系统配置。"
            case .userCancelledOrDenied(let detail):
                return detail.isEmpty ? "已取消或未获得管理员授权。" : "系统授权失败：\(detail)"
            }
        }
    }

    func inspectStatus(vendorID: UInt32, productID: UInt32) -> DisplayOverrideStatus {
        guard vendorID > 0, productID > 0 else { return .notInstalled }
        let path = DisplayOverridePath(vendorID: vendorID, productID: productID)
        let fileURL = URL(fileURLWithPath: path.fullPath)
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let inspection = DisplayOverridePlistBuilder.inspectPlistData(data) else {
            return .notInstalled
        }
        if inspection.isDeskBridgeManaged {
            return .installedByDeskBridge(inspection.logicalResolutions)
        }
        return .installedExternally
    }

    func installOverride(
        vendorID: UInt32,
        productID: UInt32,
        productName: String,
        nativeWidth: Int,
        nativeHeight: Int,
        logicalResolutions: [CustomLogicalResolution]
    ) async throws {
        guard vendorID > 0, productID > 0 else {
            throw OverrideError.invalidDisplayIdentity
        }
        let path = DisplayOverridePath(vendorID: vendorID, productID: productID)
        let data = try DisplayOverridePlistBuilder.buildPlistData(
            vendorID: vendorID,
            productID: productID,
            productName: productName,
            nativeWidth: nativeWidth,
            nativeHeight: nativeHeight,
            logicalResolutions: logicalResolutions
        )

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeskBridgeOverride-\(UUID().uuidString).plist")
        try data.write(to: tmpURL, options: .atomic)

        let shellCmd = """
        mkdir -p \(sq(path.directoryPath)) && \
        if [ -f \(sq(path.fullPath)) ] && [ ! -f \(sq(path.backupPath)) ] && ! grep -q '\(DisplayOverridePlistBuilder.managedKey)' \(sq(path.fullPath)) 2>/dev/null; then \
          cp \(sq(path.fullPath)) \(sq(path.backupPath)); \
        fi && \
        cp \(sq(tmpURL.path)) \(sq(path.fullPath)) && \
        chown root:wheel \(sq(path.fullPath)) && \
        chmod 644 \(sq(path.fullPath))
        """

        do {
            try await runAdminShell(shellCmd)
            try? FileManager.default.removeItem(at: tmpURL)
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            throw error
        }
    }

    func uninstallOverride(vendorID: UInt32, productID: UInt32) async throws {
        guard vendorID > 0, productID > 0 else {
            throw OverrideError.invalidDisplayIdentity
        }
        let path = DisplayOverridePath(vendorID: vendorID, productID: productID)
        let shellCmd = """
        if [ -f \(sq(path.backupPath)) ]; then \
          mv \(sq(path.backupPath)) \(sq(path.fullPath)) && \
          chown root:wheel \(sq(path.fullPath)) && \
          chmod 644 \(sq(path.fullPath)); \
        else \
          rm -f \(sq(path.fullPath)); \
        fi
        """
        try await runAdminShell(shellCmd)
    }

    private func runAdminShell(_ shellCommand: String) async throws {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let escaped = shellCommand
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                let appleScript = "do shell script \"\(escaped)\" with administrator privileges"

                let process = Process()
                let errPipe = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", appleScript]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = errPipe

                do {
                    try process.run()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    if process.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        let msg = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(throwing: OverrideError.userCancelledOrDenied(msg))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func sq(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
