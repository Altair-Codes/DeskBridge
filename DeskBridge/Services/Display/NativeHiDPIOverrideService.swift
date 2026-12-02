import Foundation

enum DisplayOverrideStatus: Equatable, Sendable {
    case notInstalled
    /// 已安装有效成对编码的 Override 配置（无论是本应用还是 BetterDisplay 生成）
    case installedValid([CustomLogicalResolution])
    /// 检测到旧版缺少 8 字节缓冲伴随声明的不完整配置，需重新写入升级
    case needsUpgrade

    var isValidInstalled: Bool {
        if case .installedValid = self { return true }
        return false
    }

    var hasAnyFileOnDisk: Bool {
        switch self {
        case .notInstalled: return false
        case .installedValid, .needsUpgrade: return true
        }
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
                return detail.isEmpty ? "已取消管理员授权。" : "系统授权未通过：\(detail)"
            }
        }
    }

    private var userBackupDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return appSupport.appendingPathComponent("DeskBridge/OverrideBackups", isDirectory: true)
    }

    private func backupFileURL(vendorID: UInt32, productID: UInt32) -> URL {
        let name = String(format: "DisplayVendorID-%x_DisplayProductID-%x.plist", vendorID, productID)
        return userBackupDirectory.appendingPathComponent(name)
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
        if inspection.isReadyAndValid {
            return .installedValid(inspection.logicalResolutions)
        }
        return .needsUpgrade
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
        let existingURL = URL(fileURLWithPath: path.fullPath)
        let userBackupURL = backupFileURL(vendorID: vendorID, productID: productID)

        // 若系统目录已有第三方有效 Override 且本机尚未备份，先保存在用户 Application Support 目录（不污染 /Library/Displays）
        if FileManager.default.fileExists(atPath: existingURL.path),
           !FileManager.default.fileExists(atPath: userBackupURL.path),
           let existingData = try? Data(contentsOf: existingURL),
           let inspection = DisplayOverridePlistBuilder.inspectPlistData(existingData),
           !inspection.hasLegacyCustomKey && inspection.hasValidBackingCompanions {
            try? FileManager.default.createDirectory(at: userBackupDirectory, withIntermediateDirectories: true)
            try? existingData.write(to: userBackupURL, options: .atomic)
        }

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
        rm -f \(sq(path.legacyInPlaceBackupPath)) && \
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
        let userBackupURL = backupFileURL(vendorID: vendorID, productID: productID)

        let shellCmd: String
        if FileManager.default.fileExists(atPath: userBackupURL.path) {
            shellCmd = """
            cp \(sq(userBackupURL.path)) \(sq(path.fullPath)) && \
            rm -f \(sq(path.legacyInPlaceBackupPath)) && \
            chown root:wheel \(sq(path.fullPath)) && \
            chmod 644 \(sq(path.fullPath))
            """
        } else {
            shellCmd = """
            rm -f \(sq(path.fullPath)) \(sq(path.legacyInPlaceBackupPath))
            """
        }

        try await runAdminShell(shellCmd)
        try? FileManager.default.removeItem(at: userBackupURL)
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
                        if msg.localizedCaseInsensitiveContains("cancel") || msg.contains("-128") {
                            continuation.resume(throwing: OverrideError.userCancelledOrDenied(""))
                        } else {
                            continuation.resume(throwing: OverrideError.userCancelledOrDenied(msg))
                        }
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
