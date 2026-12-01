import CoreGraphics
import Foundation

final class VirtualHiDPIManager {
    struct ActiveVirtualSessionInfo: Equatable {
        let virtualID: CGDirectDisplayID
        let nativePixelWidth: Int
        let nativePixelHeight: Int
        let logicalWidth: Int
        let logicalHeight: Int
        let refreshRate: Double
        let physicalRefreshOptions: [DisplayRefreshOption]
    }

    private struct ManagedSession {
        let physicalID: CGDirectDisplayID
        let session: DBVirtualDisplaySession
        let virtualID: CGDirectDisplayID
        let originalMode: CGDisplayMode?
        let nativePixelWidth: Int
        let nativePixelHeight: Int
        let physicalRefreshOptions: [DisplayRefreshOption]
        var logicalWidth: Int
        var logicalHeight: Int
        var refreshRate: Double
    }

    enum VirtualHiDPIError: LocalizedError {
        case runtimeUnavailable
        case createFailed
        case mirrorFailed(CGError)

        var errorDescription: String? {
            switch self {
            case .runtimeUnavailable:
                return "当前系统不支持 CGVirtualDisplay HiDPI 接口。"
            case .createFailed:
                return "创建 2× HiDPI 渲染缓冲失败。"
            case .mirrorFailed(let code):
                return "绑定硬件缩放管线失败（错误码：\(code.rawValue)）。"
            }
        }
    }

    static let virtualVendorID: UInt32 = 0x4442

    private var sessions: [CGDirectDisplayID: ManagedSession] = [:]

    var managedVirtualDisplayIDs: Set<CGDirectDisplayID> {
        Set(sessions.values.map(\.virtualID))
    }

    func activeInfo(for physicalID: CGDirectDisplayID) -> ActiveVirtualSessionInfo? {
        guard let item = sessions[physicalID] else { return nil }
        return ActiveVirtualSessionInfo(
            virtualID: item.virtualID,
            nativePixelWidth: item.nativePixelWidth,
            nativePixelHeight: item.nativePixelHeight,
            logicalWidth: item.logicalWidth,
            logicalHeight: item.logicalHeight,
            refreshRate: item.refreshRate,
            physicalRefreshOptions: item.physicalRefreshOptions
        )
    }

    func enable(
        for physicalID: CGDirectDisplayID,
        name: String,
        nativePixelWidth: Int,
        nativePixelHeight: Int,
        logicalWidth: Int,
        logicalHeight: Int,
        refreshRate: Double,
        physicalSizeMM: CGSize,
        physicalRefreshOptions: [DisplayRefreshOption]
    ) throws {
        guard DBVirtualDisplaySession.isAvailable() else {
            throw VirtualHiDPIError.runtimeUnavailable
        }

        let targetRate = refreshRate > 0 ? refreshRate : 60.0

        // 已有虚拟会话时原地热切换分辨率/刷新率，免除重建闪烁
        if var existing = sessions[physicalID] {
            if existing.session.applyLogicalWidth(
                UInt(logicalWidth),
                logicalHeight: UInt(logicalHeight),
                refreshRate: targetRate
            ) {
                existing.logicalWidth = logicalWidth
                existing.logicalHeight = logicalHeight
                existing.refreshRate = targetRate
                sessions[physicalID] = existing
                selectVirtualHiDPIMode(
                    virtualID: existing.virtualID,
                    logicalWidth: logicalWidth,
                    logicalHeight: logicalHeight,
                    targetRate: targetRate
                )
                lockPhysicalNativeOutput(
                    physicalID: physicalID,
                    nativeWidth: existing.nativePixelWidth,
                    nativeHeight: existing.nativePixelHeight,
                    targetRate: targetRate
                )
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

        // 先将虚拟主屏锁定到 2× HiDPI 模式，再绑定物理屏硬件镜像
        selectVirtualHiDPIMode(
            virtualID: virtualID,
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            targetRate: targetRate
        )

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
            nativePixelWidth: nativePixelWidth,
            nativePixelHeight: nativePixelHeight,
            physicalRefreshOptions: physicalRefreshOptions,
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            refreshRate: targetRate
        )

        // 确保镜像建立后虚拟主屏仍为 2× HiDPI，且物理屏锁定在原生 1:1 像素与目标刷新率
        selectVirtualHiDPIMode(
            virtualID: virtualID,
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight,
            targetRate: targetRate
        )
        lockPhysicalNativeOutput(
            physicalID: physicalID,
            nativeWidth: nativePixelWidth,
            nativeHeight: nativePixelHeight,
            targetRate: targetRate
        )
    }

    func updateRefreshRate(_ rate: Double, for physicalID: CGDirectDisplayID) -> Bool {
        guard var existing = sessions[physicalID], rate > 0 else { return false }
        guard existing.session.applyLogicalWidth(
            UInt(existing.logicalWidth),
            logicalHeight: UInt(existing.logicalHeight),
            refreshRate: rate
        ) else {
            return false
        }
        existing.refreshRate = rate
        sessions[physicalID] = existing
        selectVirtualHiDPIMode(
            virtualID: existing.virtualID,
            logicalWidth: existing.logicalWidth,
            logicalHeight: existing.logicalHeight,
            targetRate: rate
        )
        lockPhysicalNativeOutput(
            physicalID: physicalID,
            nativeWidth: existing.nativePixelWidth,
            nativeHeight: existing.nativePixelHeight,
            targetRate: rate
        )
        return true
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
            Thread.sleep(forTimeInterval: 0.025)
        }
        return false
    }

    private func selectVirtualHiDPIMode(
        virtualID: CGDirectDisplayID,
        logicalWidth: Int,
        logicalHeight: Int,
        targetRate: Double
    ) {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: kCFBooleanTrue as Any] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(virtualID, options) as? [CGDisplayMode] else {
            return
        }
        let candidates = modes.filter {
            $0.width == logicalWidth &&
            $0.height == logicalHeight &&
            $0.pixelWidth > $0.width
        }
        guard let best = candidates.min(by: { lhs, rhs in
            let lhsExact2x = (lhs.pixelWidth == logicalWidth * 2 && lhs.pixelHeight == logicalHeight * 2)
            let rhsExact2x = (rhs.pixelWidth == logicalWidth * 2 && rhs.pixelHeight == logicalHeight * 2)
            if lhsExact2x != rhsExact2x { return lhsExact2x }
            return abs(lhs.refreshRate - targetRate) < abs(rhs.refreshRate - targetRate)
        }) else {
            return
        }
        if let current = CGDisplayCopyDisplayMode(virtualID),
           current.width == best.width,
           current.height == best.height,
           current.pixelWidth == best.pixelWidth,
           current.pixelHeight == best.pixelHeight,
           abs(current.refreshRate - best.refreshRate) < 0.5 {
            return
        }
        CGDisplaySetDisplayMode(virtualID, best, nil)
    }

    private func lockPhysicalNativeOutput(
        physicalID: CGDirectDisplayID,
        nativeWidth: Int,
        nativeHeight: Int,
        targetRate: Double
    ) {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: kCFBooleanTrue as Any] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(physicalID, options) as? [CGDisplayMode] else {
            return
        }
        let nativeOneX = modes.filter {
            $0.width == nativeWidth &&
            $0.height == nativeHeight &&
            $0.pixelWidth == nativeWidth &&
            $0.pixelHeight == nativeHeight
        }
        let pool = nativeOneX.isEmpty
            ? modes.filter { $0.pixelWidth == nativeWidth && $0.pixelHeight == nativeHeight }
            : nativeOneX
        guard let best = pool.min(by: { lhs, rhs in
            let d0 = abs(lhs.refreshRate - targetRate)
            let d1 = abs(rhs.refreshRate - targetRate)
            if abs(d0 - d1) < 0.5 { return lhs.refreshRate > rhs.refreshRate }
            return d0 < d1
        }) else {
            return
        }
        if let current = CGDisplayCopyDisplayMode(physicalID),
           current.pixelWidth == best.pixelWidth,
           current.pixelHeight == best.pixelHeight,
           abs(current.refreshRate - best.refreshRate) < 0.5 {
            return
        }
        CGDisplaySetDisplayMode(physicalID, best, nil)
    }
}
