import CoreGraphics
import Foundation

final class VirtualHiDPIManager {
    private struct ManagedSession {
        let physicalID: CGDirectDisplayID
        let session: DBVirtualDisplaySession
        let virtualID: CGDirectDisplayID
        let originalMode: CGDisplayMode?
        var logicalWidth: Int
        var logicalHeight: Int
        var refreshRate: Double
    }

    enum VirtualHiDPIError: LocalizedError {
        case runtimeUnavailable
        case alreadyHasNativeHiDPI
        case createFailed
        case mirrorFailed(CGError)

        var errorDescription: String? {
            switch self {
            case .runtimeUnavailable: return "当前系统不支持虚拟屏 HiDPI 接口。"
            case .alreadyHasNativeHiDPI: return "该显示器已支持或已启用原生 HiDPI，无需创建虚拟屏。"
            case .createFailed: return "创建虚拟 HiDPI 显示器失败。"
            case .mirrorFailed(let code): return "配置显示器镜像失败（错误码：\(code.rawValue)）。"
            }
        }
    }

    private var sessions: [CGDirectDisplayID: ManagedSession] = [:]

    var managedVirtualDisplayIDs: Set<CGDirectDisplayID> {
        Set(sessions.values.map(\.virtualID))
    }

    func activeInfo(for physicalID: CGDirectDisplayID) -> (logicalWidth: Int, logicalHeight: Int, refreshRate: Double)? {
        guard let item = sessions[physicalID] else { return nil }
        return (item.logicalWidth, item.logicalHeight, item.refreshRate)
    }

    func enable(
        for physicalID: CGDirectDisplayID,
        name: String,
        logicalWidth: Int,
        logicalHeight: Int,
        refreshRate: Double,
        physicalSizeMM: CGSize,
        allowsVirtualDisplay: Bool
    ) throws {
        guard allowsVirtualDisplay else {
            throw VirtualHiDPIError.alreadyHasNativeHiDPI
        }
        guard DBVirtualDisplaySession.isAvailable() else {
            throw VirtualHiDPIError.runtimeUnavailable
        }

        let targetRate = refreshRate > 0 ? refreshRate : 60.0

        // 若该物理屏已有虚拟会话，直接更新虚拟屏分辨率/刷新率档位
        if var existing = sessions[physicalID] {
            if existing.session.applyLogicalWidth(UInt(logicalWidth), logicalHeight: UInt(logicalHeight), refreshRate: targetRate) {
                existing.logicalWidth = logicalWidth
                existing.logicalHeight = logicalHeight
                existing.refreshRate = targetRate
                sessions[physicalID] = existing
                alignPhysicalRefreshRate(physicalID: physicalID, targetRate: targetRate)
                return
            }
            disable(for: physicalID)
        }

        let originalMode = CGDisplayCopyDisplayMode(physicalID)
        guard let session = DBVirtualDisplaySession(
            name: "DeskBridge HiDPI · \(name)",
            logicalWidth: UInt(logicalWidth),
            logicalHeight: UInt(logicalHeight),
            refreshRate: targetRate,
            sizeInMillimeters: physicalSizeMM,
            serialNumber: UInt32(physicalID),
            terminationHandler: nil
        ) else {
            throw VirtualHiDPIError.createFailed
        }

        let virtualID = session.displayID
        guard waitForDisplayOnline(virtualID, timeoutSeconds: 1.5) else {
            session.invalidate()
            throw VirtualHiDPIError.createFailed
        }

        var config: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&config)
        guard beginErr == .success, let cfg = config else {
            session.invalidate()
            throw VirtualHiDPIError.mirrorFailed(beginErr)
        }

        CGConfigureDisplayMirrorOfDisplay(cfg, physicalID, virtualID)
        let completeErr = CGCompleteDisplayConfiguration(cfg, .forSession)
        guard completeErr == .success else {
            CGCancelDisplayConfiguration(cfg)
            session.invalidate()
            throw VirtualHiDPIError.mirrorFailed(completeErr)
        }

        sessions[physicalID] = ManagedSession(
            physicalID: physicalID,
            session: session,
            virtualID: virtualID,
            originalMode: originalMode,
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            refreshRate: targetRate
        )
        alignPhysicalRefreshRate(physicalID: physicalID, targetRate: targetRate)
    }

    func disable(for physicalID: CGDirectDisplayID) {
        guard let removed = sessions.removeValue(forKey: physicalID) else { return }

        var config: CGDisplayConfigRef?
        if CGBeginDisplayConfiguration(&config) == .success, let cfg = config {
            CGConfigureDisplayMirrorOfDisplay(cfg, physicalID, kCGNullDirectDisplay)
            if let original = removed.originalMode {
                CGConfigureDisplayWithDisplayMode(cfg, physicalID, original, nil)
            }
            CGCompleteDisplayConfiguration(cfg, .forSession)
        }
        removed.session.invalidate()
    }

    func disableAll() {
        let keys = Array(sessions.keys)
        for key in keys {
            disable(for: key)
        }
    }

    func cleanupDisconnected(onlineDisplayIDs: Set<CGDirectDisplayID>) {
        let orphaned = sessions.keys.filter { !onlineDisplayIDs.contains($0) }
        for physicalID in orphaned {
            if let removed = sessions.removeValue(forKey: physicalID) {
                removed.session.invalidate()
            }
        }
    }

    private func waitForDisplayOnline(_ displayID: CGDirectDisplayID, timeoutSeconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            var count: UInt32 = 0
            var ids = [CGDirectDisplayID](repeating: 0, count: 16)
            if CGGetOnlineDisplayList(16, &ids, &count) == .success,
               ids.prefix(Int(count)).contains(displayID) {
                return true
            }
            Thread.sleep(forTimeInterval: 0.03)
        }
        return false
    }

    private func alignPhysicalRefreshRate(physicalID: CGDirectDisplayID, targetRate: Double) {
        guard let currentMode = CGDisplayCopyDisplayMode(physicalID),
              let modes = CGDisplayCopyAllDisplayModes(physicalID, nil) as? [CGDisplayMode] else {
            return
        }
        let matching = modes
            .filter { $0.pixelWidth == currentMode.pixelWidth && $0.pixelHeight == currentMode.pixelHeight }
            .min { abs($0.refreshRate - targetRate) < abs($1.refreshRate - targetRate) }
        if let best = matching, abs(best.refreshRate - currentMode.refreshRate) > 0.5 {
            CGDisplaySetDisplayMode(physicalID, best, nil)
        }
    }
}
