import AppKit
import CryptoKit
import Foundation

final class AppUpdater {
    enum UpdaterError: LocalizedError {
        case invalidRepository
        case networkError(String)
        case checksumMismatch
        case unpackFailed(String)
        case bundleMismatch
        case readOnlyInstallLocation(String)

        var errorDescription: String? {
            switch self {
            case .invalidRepository:
                return "GitHub 仓库格式无效，请使用 owner/repo（例如 Altair-Codes/DeskBridge）。"
            case .networkError(let msg):
                return "检查或下载更新失败：\(msg)"
            case .checksumMismatch:
                return "安装包 SHA-256 校验未通过，已中止更新以保护系统安全。"
            case .unpackFailed(let msg):
                return "解压更新包失败：\(msg)"
            case .bundleMismatch:
                return "更新包内的应用标识与当前 DeskBridge 不一致，已中止。"
            case .readOnlyInstallLocation(let path):
                return "当前应用位于只读或受限目录（\(path)），请先将 DeskBridge.app 拖入“应用程序”后再执行热更新。"
            }
        }
    }

    private func makeEphemeralSession(delegate: URLSessionDelegate? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 120
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    func checkForUpdates(repository: String, currentVersion: String) async throws -> ReleaseCheckResult {
        let cleaned = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = cleaned.split(separator: "/")
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            throw UpdaterError.invalidRepository
        }

        let urlString = "https://api.github.com/repos/\(parts[0])/\(parts[1])/releases/latest"
        guard let url = URL(string: urlString) else {
            throw UpdaterError.invalidRepository
        }

        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("DeskBridge/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let session = makeEphemeralSession()
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdaterError.networkError("无效响应")
        }
        if http.statusCode == 403 || http.statusCode == 429 {
            let fallbackPayload = try await fetchLatestReleaseViaWebFallback(
                owner: String(parts[0]),
                repo: String(parts[1]),
                currentVersion: currentVersion,
                session: session
            )
            return AppUpdateCore.evaluate(currentVersionString: currentVersion, release: fallbackPayload)
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdaterError.networkError("HTTP \(http.statusCode)")
        }

        let payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        return AppUpdateCore.evaluate(currentVersionString: currentVersion, release: payload)
    }

    private func fetchLatestReleaseViaWebFallback(
        owner: String,
        repo: String,
        currentVersion: String,
        session: URLSession
    ) async throws -> GitHubReleasePayload {
        struct WebLatestResponse: Decodable {
            let tag_name: String?
        }

        guard let webURL = URL(string: "https://github.com/\(owner)/\(repo)/releases/latest") else {
            throw UpdaterError.invalidRepository
        }

        var webReq = URLRequest(url: webURL)
        webReq.setValue("application/json", forHTTPHeaderField: "Accept")
        webReq.setValue("DeskBridge/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: webReq)
        guard let http = response as? HTTPURLResponse else {
            throw UpdaterError.networkError("无效响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdaterError.networkError("HTTP \(http.statusCode)")
        }

        let decodedTag = (try? JSONDecoder().decode(WebLatestResponse.self, from: data))?.tag_name
        let urlTag = http.url.flatMap { AppUpdateCore.parseTagName(fromReleaseURL: $0) }
        guard let tagName = decodedTag ?? urlTag,
              let basePayload = AppUpdateCore.makeFallbackPayload(owner: owner, repo: repo, tagName: tagName) else {
            throw UpdaterError.networkError("无法解析最新版本标签")
        }

        guard let zipAsset = basePayload.assets.first else {
            return basePayload
        }

        var headReq = URLRequest(url: zipAsset.browserDownloadURL)
        headReq.httpMethod = "HEAD"
        headReq.setValue("DeskBridge/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        if let (_, headResp) = try? await session.data(for: headReq),
           let headHTTP = headResp as? HTTPURLResponse {
            if (200...299).contains(headHTTP.statusCode) {
                let len = headHTTP.expectedContentLength > 0 ? Int(headHTTP.expectedContentLength) : 0
                return AppUpdateCore.makeFallbackPayload(owner: owner, repo: repo, tagName: tagName, zipSize: len) ?? basePayload
            }
            if headHTTP.statusCode == 404 {
                return GitHubReleasePayload(
                    tagName: basePayload.tagName,
                    name: basePayload.name,
                    body: basePayload.body,
                    htmlURL: basePayload.htmlURL,
                    publishedAt: nil,
                    draft: false,
                    prerelease: basePayload.prerelease,
                    assets: []
                )
            }
        }
        return basePayload
    }

    func downloadAndStage(
        release: ReleaseInfo,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeskBridgeUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let zipURL = workDir.appendingPathComponent(release.zipAsset.name)
        try await downloadFile(from: release.zipAsset.browserDownloadURL, to: zipURL, onProgress: onProgress)

        if let shaAsset = release.sha256Asset {
            let shaSession = makeEphemeralSession()
            defer { shaSession.finishTasksAndInvalidate() }
            let (shaData, shaResp) = try await shaSession.data(from: shaAsset.browserDownloadURL)
            if let http = shaResp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let expected = AppUpdateCore.parseSHA256Checksum(from: String(decoding: shaData, as: UTF8.self)) {
                let actual = try computeSHA256(fileURL: zipURL)
                guard actual == expected else {
                    try? FileManager.default.removeItem(at: workDir)
                    throw UpdaterError.checksumMismatch
                }
            }
        }

        let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        try await unzipWithDitto(zipURL: zipURL, destination: extractDir)

        guard let stagedApp = findAppBundle(in: extractDir) else {
            throw UpdaterError.unpackFailed("未在压缩包内找到 .app 应用包")
        }

        let stagedBundle = Bundle(url: stagedApp)
        let currentID = Bundle.main.bundleIdentifier
        if let currentID, stagedBundle?.bundleIdentifier != currentID {
            throw UpdaterError.bundleMismatch
        }
        return stagedApp
    }

    @MainActor
    func installStagedUpdateAndRelaunch(
        stagedAppURL: URL,
        beforeTerminate: @MainActor () -> Bool
    ) throws {
        let currentAppURL = Bundle.main.bundleURL
        let parentDir = currentAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            throw UpdaterError.readOnlyInstallLocation(currentAppURL.path)
        }

        guard beforeTerminate() else {
            return
        }

        let pid = ProcessInfo.processInfo.processIdentifier
        let stageRoot = stagedAppURL.deletingLastPathComponent().deletingLastPathComponent()
        let backupURL = stageRoot.appendingPathComponent("DeskBridge-backup.app")
        let scriptURL = stageRoot.appendingPathComponent("apply-update.sh")
        let signingStatus = CodeSigningDiagnostics.inspectCurrentProcess()
        let preferredLocalCert: String = {
            guard !signingStatus.isAdHocSigned,
                  let authority = signingStatus.signingAuthority,
                  !authority.isEmpty,
                  !authority.hasPrefix("Developer ID Application"),
                  !authority.hasPrefix("Apple ") else {
                return ""
            }
            return authority
        }()

        let script = """
        #!/bin/zsh
        set -e
        TARGET="\(escapeShell(currentAppURL.path))"
        SOURCE="\(escapeShell(stagedAppURL.path))"
        BACKUP="\(escapeShell(backupURL.path))"
        STAGE_ROOT="\(escapeShell(stageRoot.path))"
        PREFERRED_LOCAL_CERT="\(escapeShell(preferredLocalCert))"
        PID=\(pid)

        for _ in {1..100}; do
          if ! kill -0 "$PID" 2>/dev/null; then
            break
          fi
          sleep 0.1
        done

        rm -rf "$BACKUP"
        if [ -d "$TARGET" ]; then
          mv "$TARGET" "$BACKUP"
        fi
        if /usr/bin/ditto "$SOURCE" "$TARGET"; then
          /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
          if /usr/bin/codesign -dv "$TARGET" 2>&1 | /usr/bin/grep -q '^Signature=adhoc$'; then
            IDENTITIES="$(/usr/bin/security find-identity -v -p codesigning 2>/dev/null || true)"
            LOCAL_CERT=""
            for CANDIDATE in "$PREFERRED_LOCAL_CERT" "DeskBridge Local Signing"; do
              [ -z "$CANDIDATE" ] && continue
              LOCAL_CERT="$(printf '%s\n' "$IDENTITIES" | /usr/bin/grep -F "\\"$CANDIDATE\\"" | /usr/bin/head -n 1 | /usr/bin/awk '{print $2}' || true)"
              [ -n "$LOCAL_CERT" ] && break
            done
            if [ -n "$LOCAL_CERT" ]; then
              if [ -f "$TARGET/Contents/Helpers/DeskBridgeFanHelper" ]; then
                /usr/bin/codesign --force --timestamp=none --identifier "com.songh.deskbridge.fanhelper" --sign "$LOCAL_CERT" "$TARGET/Contents/Helpers/DeskBridgeFanHelper" >/dev/null 2>&1 || true
              fi
              /usr/bin/codesign --force --timestamp=none --sign "$LOCAL_CERT" "$TARGET" >/dev/null 2>&1 || true
            fi
          fi
          open -n "$TARGET"
          rm -rf "$STAGE_ROOT"
        else
          if [ -d "$BACKUP" ]; then
            mv "$BACKUP" "$TARGET"
          fi
          exit 1
        fi
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [scriptURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        NSApp.terminate(nil)
    }

    private func downloadFile(
        from url: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
            let onProgress: @Sendable (Double) -> Void
            var continuation: CheckedContinuation<URL, Error>?
            let destination: URL

            init(destination: URL, onProgress: @escaping @Sendable (Double) -> Void) {
                self.destination = destination
                self.onProgress = onProgress
            }

            func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
                guard totalBytesExpectedToWrite > 0 else { return }
                let ratio = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
                DispatchQueue.main.async {
                    self.onProgress(min(max(ratio, 0), 1))
                }
            }

            func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
                if let http = downloadTask.response as? HTTPURLResponse,
                   !(200...299).contains(http.statusCode) {
                    continuation?.resume(throwing: UpdaterError.networkError("HTTP \(http.statusCode)"))
                    continuation = nil
                    return
                }
                do {
                    if FileManager.default.fileExists(atPath: destination.path) {
                        try FileManager.default.removeItem(at: destination)
                    }
                    try FileManager.default.moveItem(at: location, to: destination)
                    continuation?.resume(returning: destination)
                    continuation = nil
                } catch {
                    continuation?.resume(throwing: error)
                    continuation = nil
                }
            }

            func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
                if let error {
                    continuation?.resume(throwing: error)
                    continuation = nil
                }
            }
        }

        let delegate = ProgressDelegate(destination: destination, onProgress: onProgress)
        let dlSession = makeEphemeralSession(delegate: delegate)
        defer { dlSession.finishTasksAndInvalidate() }

        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            delegate.continuation = continuation
            dlSession.downloadTask(with: url).resume()
        }
    }

    private func computeSHA256(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func unzipWithDitto(zipURL: URL, destination: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                let errPipe = Pipe()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                proc.arguments = ["-x", "-k", zipURL.path, destination.path]
                proc.standardError = errPipe
                do {
                    try proc.run()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: UpdaterError.unpackFailed(String(decoding: errData, as: UTF8.self)))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func findAppBundle(in root: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for case let url as URL in enumerator {
            if url.pathExtension == "app" {
                return url
            }
        }
        return nil
    }

    private func escapeShell(_ path: String) -> String {
        path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "`", with: "\\`")
    }
}
