import Darwin
import Foundation

final class FanHelperClient {
    enum HelperError: LocalizedError {
        case bundledHelperMissing
        case userCancelledOrDenied(String)
        case socketConnectionFailed(String)
        case commandRejected(String)

        var errorDescription: String? {
            switch self {
            case .bundledHelperMissing:
                return "应用包内缺少 DeskBridgeFanHelper 组件，请重新构建或下载完整版本。"
            case .userCancelledOrDenied(let detail):
                return detail.isEmpty ? "已取消管理员授权。" : "系统授权未通过：\(detail)"
            case .socketConnectionFailed(let detail):
                return "无法连接温控特权助手：\(detail)"
            case .commandRejected(let detail):
                return "温控命令执行失败：\(detail)"
            }
        }
    }

    static let helperLabel = "com.songh.deskbridge.fanhelper"
    static let bundledVersion = "1"
    static let installedBinaryPath = "/Library/Application Support/DeskBridge/DeskBridgeFanHelper"
    static let launchDaemonPlistPath = "/Library/LaunchDaemons/com.songh.deskbridge.fanhelper.plist"
    static let socketPath = "/var/run/com.songh.deskbridge.fanhelper.sock"

    var bundledHelperURL: URL? {
        let helpersURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/DeskBridgeFanHelper")
        if FileManager.default.isExecutableFile(atPath: helpersURL.path) {
            return helpersURL
        }
        if let aux = Bundle.main.url(forAuxiliaryExecutable: "DeskBridgeFanHelper"),
           FileManager.default.isExecutableFile(atPath: aux.path) {
            return aux
        }
        return nil
    }

    func inspectStatus(capability: MacThermalCapability) -> FanHelperStatus {
        guard capability.isFanControlSupported else {
            return .unavailableOnThisMac
        }
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: Self.installedBinaryPath),
              fm.fileExists(atPath: Self.launchDaemonPlistPath) else {
            return .notInstalled
        }
        if let reply = try? sendCommand("VERSION"), reply.hasPrefix("OK ") {
            let ver = reply.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
            if ver == Self.bundledVersion {
                return .ready(version: ver)
            }
            return .needsUpdate(installedVersion: ver, bundledVersion: Self.bundledVersion)
        }
        return .notInstalled
    }

    func installHelper() async throws {
        guard let sourceURL = bundledHelperURL else {
            throw HelperError.bundledHelperMissing
        }

        let plistContent = makeLaunchDaemonPlist()
        let tmpPlist = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeskBridgeFanHelper-\(UUID().uuidString).plist")
        try Data(plistContent.utf8).write(to: tmpPlist, options: .atomic)

        let installDir = "/Library/Application Support/DeskBridge"
        let cmd = """
        mkdir -p \(sq(installDir)) && \
        /bin/cp \(sq(sourceURL.path)) \(sq(Self.installedBinaryPath)) && \
        /usr/sbin/chown root:wheel \(sq(Self.installedBinaryPath)) && \
        /bin/chmod 755 \(sq(Self.installedBinaryPath)) && \
        /usr/bin/codesign --force --sign - \(sq(Self.installedBinaryPath)) >/dev/null 2>&1 || true && \
        /bin/cp \(sq(tmpPlist.path)) \(sq(Self.launchDaemonPlistPath)) && \
        /usr/sbin/chown root:wheel \(sq(Self.launchDaemonPlistPath)) && \
        /bin/chmod 644 \(sq(Self.launchDaemonPlistPath)) && \
        /bin/launchctl bootout system/\(Self.helperLabel) >/dev/null 2>&1 || true && \
        /bin/launchctl bootstrap system \(sq(Self.launchDaemonPlistPath))
        """

        do {
            try await runAdminShell(cmd)
            try? FileManager.default.removeItem(at: tmpPlist)
        } catch {
            try? FileManager.default.removeItem(at: tmpPlist)
            throw error
        }
    }

    func uninstallHelper() async throws {
        _ = try? sendCommand("AUTO_ALL")
        let cmd = """
        /bin/launchctl bootout system/\(Self.helperLabel) >/dev/null 2>&1 || true && \
        /bin/rm -f \(sq(Self.launchDaemonPlistPath)) \(sq(Self.installedBinaryPath)) \(sq(Self.socketPath))
        """
        try await runAdminShell(cmd)
    }

    func setFanRPM(fanIndex: Int, rpm: Double) throws {
        let pid = getpid()
        let rounded = Int(rpm.rounded())
        let reply = try sendCommand("SET \(fanIndex) \(rounded) \(pid)")
        guard reply.hasPrefix("OK") else {
            throw HelperError.commandRejected(reply)
        }
    }

    func setFanAuto(fanIndex: Int) throws {
        let reply = try sendCommand("AUTO \(fanIndex)")
        guard reply.hasPrefix("OK") else {
            throw HelperError.commandRejected(reply)
        }
    }

    func restoreAllAuto() throws {
        let reply = try sendCommand("AUTO_ALL")
        guard reply.hasPrefix("OK") else {
            throw HelperError.commandRejected(reply)
        }
    }

    func sendHeartbeat() throws {
        let pid = getpid()
        let reply = try sendCommand("HEARTBEAT \(pid)")
        guard reply.hasPrefix("OK") else {
            throw HelperError.commandRejected(reply)
        }
    }

    private func sendCommand(_ command: String) throws -> String {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw HelperError.socketConnectionFailed(String(cString: strerror(errno)))
        }
        defer { Darwin.close(fd) }

        var noSignal: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(Self.socketPath.utf8CString)
        guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            throw HelperError.socketConnectionFailed("Socket 路径过长")
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: pathBytes.count) { dst in
                for i in 0..<pathBytes.count {
                    dst[i] = pathBytes[i]
                }
            }
        }

        let addrLen = socklen_t(MemoryLayout.size(ofValue: addr.sun_family) + pathBytes.count)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }
        guard connectResult == 0 else {
            throw HelperError.socketConnectionFailed(String(cString: strerror(errno)))
        }

        let payload = Array((command + "\n").utf8)
        let sent = payload.withUnsafeBytes { buf in
            Darwin.write(fd, buf.baseAddress!, buf.count)
        }
        guard sent == payload.count else {
            throw HelperError.socketConnectionFailed("写入失败")
        }

        var readBuf = [UInt8](repeating: 0, count: 256)
        let n = Darwin.read(fd, &readBuf, readBuf.count - 1)
        guard n > 0 else {
            throw HelperError.socketConnectionFailed("未收到助手响应")
        }
        return String(decoding: readBuf.prefix(n), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func makeLaunchDaemonPlist() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(Self.helperLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(Self.installedBinaryPath)</string>
            </array>
            <key>RunAtLoad</key>
            <false/>
            <key>Sockets</key>
            <dict>
                <key>Listeners</key>
                <dict>
                    <key>SockPathName</key>
                    <string>\(Self.socketPath)</string>
                    <key>SockPathMode</key>
                    <integer>438</integer>
                </dict>
            </dict>
        </dict>
        </plist>
        """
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
                            continuation.resume(throwing: HelperError.userCancelledOrDenied(""))
                        } else {
                            continuation.resume(throwing: HelperError.userCancelledOrDenied(msg))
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
