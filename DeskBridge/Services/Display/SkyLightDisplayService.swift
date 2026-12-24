import CoreGraphics
import Darwin
import Foundation

/// 封装 macOS `SkyLight.framework` 底层显示模式枚举、隐藏原分辨率 2× HiDPI 直切与免拔线软重连能力。
/// 所有符号通过 `dlsym` 动态解析，缺失时安全降级，绝不崩溃。
final class SkyLightDisplayService: @unchecked Sendable {
    static let shared = SkyLightDisplayService()

    struct SkyLightMode: Equatable, Sendable {
        let modeNumber: Int32
        let logicalWidth: Int
        let logicalHeight: Int
        let pixelWidth: Int
        let pixelHeight: Int
        let refreshRate: Double
        let scale: Float
        let flags: UInt32
        let depth: UInt32

        var isHiDPI: Bool {
            abs(scale - 2.0) < 0.05 && pixelWidth >= logicalWidth * 2
        }

        var isLoDPI: Bool {
            abs(scale - 1.0) < 0.05 && pixelWidth == logicalWidth
        }

        var bitsPerSample: Int {
            depth == 8 ? 10 : 8
        }

        var descriptor: DisplayModeDescriptor {
            DisplayModeDescriptor(
                logicalWidth: logicalWidth,
                logicalHeight: logicalHeight,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight,
                refreshRate: refreshRate
            )
        }

        var candidate: DisplayModeCandidate {
            DisplayModeCandidate(
                modeNumber: modeNumber,
                logicalWidth: logicalWidth,
                logicalHeight: logicalHeight,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight,
                refreshRate: refreshRate,
                scale: Double(scale),
                depth: depth,
                flags: flags
            )
        }
    }

    enum SoftReconnectError: LocalizedError {
        case unsupported
        case requiresAnotherOnlineDisplay
        case failedToDisable(CGError)
        case failedToComeBack(CGError)

        var errorDescription: String? {
            switch self {
            case .unsupported:
                return "当前系统版本不支持软件重连显示器，请重插一次视频线生效。"
            case .requiresAnotherOnlineDisplay:
                return "当前仅连接这一台屏幕，为防止黑屏未执行软件断连；请重插一次显示器视频线或注销重登生效。"
            case .failedToDisable(let err):
                return "软件重连断开阶段未成功（错误码：\(err.rawValue)），请手动重插视频线。"
            case .failedToComeBack(let err):
                return "显示器重连握手超时（错误码：\(err.rawValue)），请重插视频线恢复。"
            }
        }
    }

    private struct PendingReconnect: Codable, Equatable {
        let displayID: UInt32
        let vendorID: UInt32
        let productID: UInt32
    }

    private typealias ConfigureEnabledFn = @convention(c) (CGDisplayConfigRef?, UInt32, Bool) -> Int32
    private typealias DisplayListFn = @convention(c) (UInt32, UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?) -> Int32
    private typealias ModeCountFn = @convention(c) (UInt32, UnsafeMutablePointer<Int32>?) -> Int32
    private typealias CurrentModeFn = @convention(c) (UInt32, UnsafeMutablePointer<Int32>?) -> Int32
    private typealias ModeDescriptionFn = @convention(c) (UInt32, Int32, UnsafeMutableRawPointer?, Int32) -> Int32
    private typealias ConfigureModeFn = @convention(c) (CGDisplayConfigRef?, UInt32, Int32) -> Int32
    private typealias SetRotationFn = @convention(c) (CGDirectDisplayID, Int32) -> Int32
    private typealias GetUnderscanFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>?) -> Int32
    private typealias SetUnderscanFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let descriptionByteLength = 212

    private let configureEnabledFn: ConfigureEnabledFn?
    private let displayListFn: DisplayListFn?
    private let modeCountFn: ModeCountFn?
    private let currentModeFn: CurrentModeFn?
    private let modeDescriptionFn: ModeDescriptionFn?
    private let configureModeFn: ConfigureModeFn?
    private let setRotationFn: SetRotationFn?
    private let getUnderscanFn: GetUnderscanFn?
    private let setUnderscanFn: SetUnderscanFn?
    private static let monitorPanelHandle = dlopen("/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel", RTLD_LAZY)

    struct MPModeMetadata: Sendable {
        let isVariableRefreshRate: Bool
        let refreshLabel: String?
        let isDefault: Bool
        let isNative: Bool
    }

    private static var pendingReconnectFileURL: URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return root.appendingPathComponent("DeskBridge/pending-reconnect.json")
    }

    static var hasPendingReconnect: Bool {
        FileManager.default.fileExists(atPath: pendingReconnectFileURL.path)
    }

    private init() {
        let handles: [UnsafeMutableRawPointer?] = [
            dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
            dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)
        ]

        func resolve<T>(_ names: [String], as type: T.Type) -> T? {
            for name in names {
                for handle in handles {
                    guard let handle, let sym = dlsym(handle, name) else { continue }
                    return unsafeBitCast(sym, to: type)
                }
            }
            return nil
        }

        configureEnabledFn = resolve(["SLSConfigureDisplayEnabled", "CGSConfigureDisplayEnabled"], as: ConfigureEnabledFn.self)
        displayListFn = resolve(["SLSGetDisplayList", "CGSGetDisplayList"], as: DisplayListFn.self)
        modeCountFn = resolve(["CGSGetNumberOfDisplayModes", "SLSGetNumberOfDisplayModes"], as: ModeCountFn.self)
        currentModeFn = resolve(["CGSGetCurrentDisplayMode", "SLSGetCurrentDisplayMode"], as: CurrentModeFn.self)
        modeDescriptionFn = resolve(["CGSGetDisplayModeDescriptionOfLength", "SLSGetDisplayModeDescriptionOfLength"], as: ModeDescriptionFn.self)
        configureModeFn = resolve(["CGSConfigureDisplayMode", "SLSConfigureDisplayMode"], as: ConfigureModeFn.self)
        setRotationFn = resolve(["SLSSetDisplayRotation"], as: SetRotationFn.self)
        getUnderscanFn = resolve(["SLSDisplayGetUnderscan"], as: GetUnderscanFn.self)
        setUnderscanFn = resolve(["SLSDisplaySetUnderscan"], as: SetUnderscanFn.self)
    }

    var canListAndConfigureModes: Bool {
        modeCountFn != nil && modeDescriptionFn != nil && configureModeFn != nil
    }

    var canToggleDisplayConnection: Bool {
        configureEnabledFn != nil && displayListFn != nil
    }

    /// 判断当前是否可安全执行软件热插拔重连（要求不是内屏，且至少有另一块真实可见屏幕在线，防止单屏黑屏）
    func canSoftReconnect(displayID: CGDirectDisplayID) -> Bool {
        guard canToggleDisplayConnection, CGDisplayIsBuiltin(displayID) == 0 else {
            return false
        }
        return onlineDisplayIDs().contains { otherID in
            guard otherID != displayID else { return false }
            let vendor = CGDisplayVendorNumber(otherID)
            return vendor != 0 && vendor <= 0xFFFF
        }
    }

    /// 读取 SkyLight 完整桌面可用模式列表（含被 `CGDisplayCopyAllDisplayModes` 隐藏的原分辨率 2× HiDPI 模式）。
    /// 通过 `validRefreshRatesHz` 过滤掉超出物理面板真实刷新率能力的合成条目（如 60Hz 面板上的 75Hz 合成项）。
    func usableModes(
        for displayID: CGDirectDisplayID,
        validRefreshRatesHz: Set<Int> = []
    ) -> [SkyLightMode] {
        guard canListAndConfigureModes, let modeCountFn, let modeDescriptionFn else {
            return []
        }
        var count: Int32 = 0
        guard modeCountFn(displayID, &count) == 0, count > 0 else {
            return []
        }

        var buffer = [UInt8](repeating: 0, count: Self.descriptionByteLength)
        var modes: [SkyLightMode] = []
        modes.reserveCapacity(Int(count))

        for index in 0..<count {
            let status = buffer.withUnsafeMutableBytes { rawPtr in
                modeDescriptionFn(displayID, index, rawPtr.baseAddress, Int32(Self.descriptionByteLength))
            }
            guard status == 0, let decoded = Self.decodeMode(buffer) else { continue }
            // Apple Silicon 上部分 HiDPI 模式由 WindowServer 托管时序（freq == 0），必须放行
            if !validRefreshRatesHz.isEmpty, decoded.refreshRate > 0 {
                let hz = Int(decoded.refreshRate.rounded())
                let matchesValidRate = validRefreshRatesHz.contains { abs($0 - hz) <= 2 }
                guard matchesValidRate else { continue }
            }
            modes.append(decoded)
        }
        return modes
    }

    /// 通过 `CGSGetCurrentDisplayMode` / `SLSGetCurrentDisplayMode` O(1) 读取显示器当前激活的真实 SkyLight 模式
    func currentMode(for displayID: CGDirectDisplayID) -> SkyLightMode? {
        guard let currentModeFn, let modeDescriptionFn else { return nil }
        var modeNumber: Int32 = -1
        guard currentModeFn(displayID, &modeNumber) == 0, modeNumber >= 0 else { return nil }

        var buffer = [UInt8](repeating: 0, count: Self.descriptionByteLength)
        let status = buffer.withUnsafeMutableBytes { raw in
            modeDescriptionFn(displayID, modeNumber, raw.baseAddress, Int32(Self.descriptionByteLength))
        }
        guard status == 0 else { return nil }
        return Self.decodeMode(buffer)
    }

    /// 优先用 O(1) `currentMode(for:)` 获取当前真实 SkyLight 模式；若底层未提供则回退索引查找
    func activeSkyLightMode(for displayID: CGDirectDisplayID, ioDisplayModeID: Int32?) -> SkyLightMode? {
        if let direct = currentMode(for: displayID) {
            return direct
        }
        guard let ioDisplayModeID else { return nil }
        return usableModes(for: displayID).first { $0.modeNumber == ioDisplayModeID }
    }

    /// 使用指定的 SkyLight 模式号直接切换显示模式
    func applyRawMode(displayID: CGDirectDisplayID, modeNumber: Int32) -> Bool {
        guard canListAndConfigureModes, let configureModeFn else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else {
            return false
        }
        let err = configureModeFn(cfg, displayID, modeNumber)
        guard err == 0 else {
            CGCancelDisplayConfiguration(cfg)
            return false
        }
        return CGCompleteDisplayConfiguration(cfg, .permanently) == .success
    }

    func switchToExactMode(displayID: CGDirectDisplayID, modeNumber: Int32) -> Bool {
        applyRawMode(displayID: displayID, modeNumber: modeNumber)
    }

    /// 在保持当前分辨率、HiDPI 状态与刷新率不变的前提下切换 8-bit / 10-bit 色深。
    func switchColorDepth(displayID: CGDirectDisplayID, bitsPerSample: Int) -> Bool {
        guard let current = currentMode(for: displayID) else { return false }
        let targetDepth: UInt32 = (bitsPerSample >= 10) ? 8 : 4
        if current.depth == targetDepth {
            return true
        }
        let meta = fetchModeMetadata(for: displayID)
        let currentIsVRR = meta[current.modeNumber]?.isVariableRefreshRate

        let all = usableModes(for: displayID)
        let matching = all.filter { mode in
            mode.logicalWidth == current.logicalWidth &&
            mode.logicalHeight == current.logicalHeight &&
            mode.isHiDPI == current.isHiDPI &&
            mode.depth == targetDepth &&
            abs(mode.refreshRate - current.refreshRate) <= 1.0
        }

        let sorted = matching.sorted { lhs, rhs in
            if let currentIsVRR {
                let lv = meta[lhs.modeNumber]?.isVariableRefreshRate == currentIsVRR
                let rv = meta[rhs.modeNumber]?.isVariableRefreshRate == currentIsVRR
                if lv != rv { return lv }
            }
            return lhs.modeNumber < rhs.modeNumber
        }
        guard let chosen = sorted.first else { return false }
        return applyRawMode(displayID: displayID, modeNumber: chosen.modeNumber)
    }

    func currentRotationDegrees(for displayID: CGDirectDisplayID) -> Int {
        Int(CGDisplayRotation(displayID).rounded())
    }

    var canSetRotation: Bool {
        setRotationFn != nil
    }

    func setRotation(displayID: CGDirectDisplayID, degrees: Int) -> Bool {
        guard let setRotationFn, [0, 90, 180, 270].contains(degrees) else { return false }
        return setRotationFn(displayID, Int32(degrees)) == 0
    }

    func getUnderscan(for displayID: CGDirectDisplayID) -> Double? {
        guard let getUnderscanFn else { return nil }
        var value: Float = -1
        guard getUnderscanFn(displayID, &value) == 0, value >= 0.5, value <= 1.2 else {
            return nil
        }
        return Double(value)
    }

    func setUnderscan(displayID: CGDirectDisplayID, ratio: Double) -> Bool {
        guard let setUnderscanFn else { return false }
        let clamped = Float(min(max(ratio, 0.85), 1.0))
        return setUnderscanFn(displayID, clamped) == 0
    }

    /// 读取 MonitorPanel 私有辅助元数据，区分可变刷新率 (VRR, 例如 48-165Hz) 与默认/原生标记。
    func fetchModeMetadata(for displayID: CGDirectDisplayID) -> [Int32: MPModeMetadata] {
        guard Self.monitorPanelHandle != nil,
              let cls = NSClassFromString("MPDisplay") as? NSObject.Type else {
            return [:]
        }
        let initSel = NSSelectorFromString("initWithCGSDisplayID:")
        guard cls.instancesRespond(to: initSel),
              let imp = class_getMethodImplementation(cls, initSel) else {
            return [:]
        }
        let alloc = cls.perform(NSSelectorFromString("alloc")).takeUnretainedValue()
        typealias InitFn = @convention(c) (AnyObject, Selector, CGDirectDisplayID) -> AnyObject?
        let initFn = unsafeBitCast(imp, to: InitFn.self)
        guard let disp = initFn(alloc, initSel, displayID) else { return [:] }

        let defaultNum = (disp.responds(to: NSSelectorFromString("defaultMode"))
            ? ((disp.value(forKey: "defaultMode") as? NSObject)?.value(forKey: "modeNumber") as? Int)
            : nil).map { Int32($0) }
        let nativeNum = (disp.responds(to: NSSelectorFromString("nativeMode"))
            ? ((disp.value(forKey: "nativeMode") as? NSObject)?.value(forKey: "modeNumber") as? Int)
            : nil).map { Int32($0) }

        guard disp.responds(to: NSSelectorFromString("allModes")),
              let modes = disp.perform(NSSelectorFromString("allModes"))?.takeUnretainedValue() as? [NSObject] else {
            return [:]
        }

        var dict: [Int32: MPModeMetadata] = [:]
        dict.reserveCapacity(modes.count)
        for m in modes {
            guard let numInt = m.value(forKey: "modeNumber") as? Int else { continue }
            let num = Int32(numInt)
            let rawRefreshStr = m.value(forKey: "refreshString") as? String
            let isVariable = rawRefreshStr?.localizedCaseInsensitiveContains("Variable") ?? false
            let cleanedRefresh = rawRefreshStr?
                .replacingOccurrences(of: "Hertz", with: "Hz")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let isDefault = (defaultNum == num)
            let isNative = (nativeNum == num)
            dict[num] = MPModeMetadata(
                isVariableRefreshRate: isVariable,
                refreshLabel: cleanedRefresh,
                isDefault: isDefault,
                isNative: isNative
            )
        }
        return dict
    }

    /// 在 `softReconnect` 后轮询等待 WindowServer 装载完成指定逻辑分辨率的 HiDPI 模式（最长 2.5 秒）
    func waitForHiDPIMode(
        displayID: CGDirectDisplayID,
        logicalWidth: Int,
        logicalHeight: Int,
        validRefreshRatesHz: Set<Int>,
        timeoutSeconds: TimeInterval = 2.5
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            let hasMatch = usableModes(for: displayID, validRefreshRatesHz: validRefreshRatesHz).contains {
                $0.logicalWidth == logicalWidth && $0.logicalHeight == logicalHeight && $0.isHiDPI
            }
            if hasMatch {
                return true
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return false
    }

    /// 按色深与刷新率降档优先级切换至指定逻辑分辨率与 HiDPI/LoDPI 状态的 SkyLight 模式（绝不改变目标逻辑分辨率）
    func switchToMode(
        displayID: CGDirectDisplayID,
        logicalWidth: Int,
        logicalHeight: Int,
        hiDPI: Bool,
        preferredRefreshRate: Double,
        validRefreshRatesHz: Set<Int>
    ) -> Bool {
        guard canListAndConfigureModes else { return false }
        let candidates = usableModes(for: displayID, validRefreshRatesHz: validRefreshRatesHz).map(\.candidate)
        let preferredDepth = currentMode(for: displayID)?.depth
        let ranked = hiDPI
            ? DisplayModeSelector.rankedHiDPICandidates(
                modes: candidates,
                targetLogicalWidth: logicalWidth,
                targetLogicalHeight: logicalHeight,
                preferredRefreshRate: preferredRefreshRate,
                preferredDepth: preferredDepth,
                validRefreshRatesHz: validRefreshRatesHz
            )
            : DisplayModeSelector.rankedLoDPICandidates(
                modes: candidates,
                targetLogicalWidth: logicalWidth,
                targetLogicalHeight: logicalHeight,
                preferredRefreshRate: preferredRefreshRate,
                preferredDepth: preferredDepth,
                validRefreshRatesHz: validRefreshRatesHz
            )

        for chosen in ranked {
            // 安全硬校验：确保目标逻辑宽高与缩放状态 100% 匹配，杜绝误切高分 LoDPI 导致鼠标与界面缩小的风险
            guard chosen.logicalWidth == logicalWidth,
                  chosen.logicalHeight == logicalHeight,
                  chosen.isHiDPI == hiDPI else {
                continue
            }
            if applyRawMode(displayID: displayID, modeNumber: chosen.modeNumber) {
                return true
            }
        }
        return false
    }

    /// 软件热插拔重连外接显示器，使新写入的 Override Plist 立即被 WindowServer 重载而无需手拔线缆或重启
    @discardableResult
    func softReconnect(displayID: CGDirectDisplayID) async throws -> CGDirectDisplayID {
        guard canToggleDisplayConnection else {
            throw SoftReconnectError.unsupported
        }
        guard canSoftReconnect(displayID: displayID) else {
            throw SoftReconnectError.requiresAnotherOnlineDisplay
        }

        let pending = PendingReconnect(
            displayID: displayID,
            vendorID: CGDisplayVendorNumber(displayID),
            productID: CGDisplayModelNumber(displayID)
        )
        savePendingReconnects([pending])

        let offErr = setDisplayEnabled(displayID: displayID, enabled: false)
        let wentOffline = await waitUntil(timeoutSeconds: 5.0) {
            !self.onlineDisplayIDs().contains(displayID)
        }
        guard wentOffline else {
            clearPendingReconnects()
            throw SoftReconnectError.failedToDisable(offErr)
        }

        try? await Task.sleep(for: .milliseconds(350))

        let reconnectTargetID = resolveDisabledDisplayID(matching: pending)
        let onErr = setDisplayEnabled(displayID: reconnectTargetID, enabled: true)
        let cameBack = await waitUntil(timeoutSeconds: 8.0) {
            self.findOnlineDisplayID(matching: pending) != nil
        }
        guard cameBack, let restoredID = findOnlineDisplayID(matching: pending) else {
            throw SoftReconnectError.failedToComeBack(onErr)
        }

        clearPendingReconnects()
        try? await Task.sleep(for: .milliseconds(300))
        return restoredID
    }

    /// 启动时检查上次软重连是否因异常中断遗留未点亮的外接屏，若有则自动恢复点亮
    func recoverStrandedDisplaysIfNeeded() async {
        let stranded = loadPendingReconnects()
        guard !stranded.isEmpty else { return }
        for item in stranded where findOnlineDisplayID(matching: item) == nil {
            let target = resolveDisabledDisplayID(matching: item)
            _ = setDisplayEnabled(displayID: target, enabled: true)
            _ = await waitUntil(timeoutSeconds: 6.0) {
                self.findOnlineDisplayID(matching: item) != nil
            }
        }
        clearPendingReconnects()
    }

    // MARK: - Private Helpers

    private static func decodeMode(_ bytes: [UInt8]) -> SkyLightMode? {
        guard bytes.count >= descriptionByteLength else { return nil }
        return bytes.withUnsafeBytes { raw in
            let number = Int32(bitPattern: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
            let flags = raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)
            let width = Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            let height = Int(raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self))
            let depth = raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self)
            let hz = Double(raw.loadUnaligned(fromByteOffset: 190, as: UInt16.self))
            let scale = raw.loadUnaligned(fromByteOffset: 208, as: Float.self)

            guard DisplayModeSelector.isUsableModeFlags(flags),
                  width >= 640, width <= 16384,
                  height >= 480, height <= 16384,
                  hz >= 0,
                  (abs(scale - 1.0) < 0.05 || abs(scale - 2.0) < 0.05) else {
                return nil
            }

            let factor = abs(scale - 2.0) < 0.05 ? 2 : 1
            return SkyLightMode(
                modeNumber: number,
                logicalWidth: width,
                logicalHeight: height,
                pixelWidth: width * factor,
                pixelHeight: height * factor,
                refreshRate: hz,
                scale: scale,
                flags: flags,
                depth: depth
            )
        }
    }

    private func setDisplayEnabled(displayID: CGDirectDisplayID, enabled: Bool) -> CGError {
        guard let configureEnabledFn else { return .notImplemented }
        var config: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&config)
        guard beginErr == .success, let cfg = config else { return beginErr }
        let rawErr = configureEnabledFn(cfg, displayID, enabled)
        let cgErr = CGError(rawValue: rawErr) ?? .failure
        guard cgErr == .success else {
            CGCancelDisplayConfiguration(cfg)
            return cgErr
        }
        // 使用 .forSession 确保即便断电重启也不会永久禁用显示器
        return CGCompleteDisplayConfiguration(cfg, .forSession)
    }

    private func onlineDisplayIDs() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private func allSkyLightDisplayIDs() -> [CGDirectDisplayID] {
        guard let displayListFn else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard displayListFn(UInt32(ids.count), &ids, &count) == 0 else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private func findOnlineDisplayID(matching pending: PendingReconnect) -> CGDirectDisplayID? {
        let online = onlineDisplayIDs()
        if online.contains(pending.displayID) {
            return pending.displayID
        }
        return online.first {
            CGDisplayVendorNumber($0) == pending.vendorID && CGDisplayModelNumber($0) == pending.productID
        }
    }

    private func resolveDisabledDisplayID(matching pending: PendingReconnect) -> CGDirectDisplayID {
        let all = allSkyLightDisplayIDs()
        if all.contains(pending.displayID) {
            return pending.displayID
        }
        let online = Set(onlineDisplayIDs())
        return all.first {
            !online.contains($0) &&
            CGDisplayVendorNumber($0) == pending.vendorID &&
            CGDisplayModelNumber($0) == pending.productID
        } ?? pending.displayID
    }

    private func waitUntil(timeoutSeconds: TimeInterval, predicate: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(120))
        }
        return predicate()
    }

    private func loadPendingReconnects() -> [PendingReconnect] {
        guard let data = try? Data(contentsOf: Self.pendingReconnectFileURL) else { return [] }
        return (try? JSONDecoder().decode([PendingReconnect].self, from: data)) ?? []
    }

    private func savePendingReconnects(_ items: [PendingReconnect]) {
        let dir = Self.pendingReconnectFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: Self.pendingReconnectFileURL, options: .atomic)
        }
    }

    private func clearPendingReconnects() {
        try? FileManager.default.removeItem(at: Self.pendingReconnectFileURL)
    }
}
