@preconcurrency import AVFoundation
import AppKit
import CoreMedia
import CoreVideo
import Foundation

struct CameraDeviceInfo: Identifiable, Equatable, Hashable, Sendable {
    var id: String { uniqueID }
    let uniqueID: String
    let localizedName: String
    let isContinuityOrPhone: Bool
}

enum AmbientCameraError: LocalizedError {
    case permissionDenied
    case noPhysicalCamera
    case captureTimedOut

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "请在系统设置 → 隐私与安全性 → 相机中授权 DeskBridge，才能通过摄像头感知环境光线。"
        case .noPhysicalCamera:
            return "当前未检测到可用的本地/USB 物理摄像头（已自动忽略手机连续互通相机）。"
        case .captureTimedOut:
            return "摄像头单帧环境光采样超时，请检查摄像头是否正被其他应用独占。"
        }
    }
}

/// 摄像头低频瞬时环境光采样服务：
/// - 适配低像素低帧率 USB 摄像头：跳过冷启动帧后等待自动曝光收敛（最多 ~5.5 秒），仅采顶部/边缘背景加权均值；
/// - 采完立即关闭 `AVCaptureSession`，不常亮绿灯、零图像留存；
/// - 支持智能退避（稳态拉长周期）、息屏自动暂停及仅手动/唤醒模式。
final class AmbientLightCameraService: @unchecked Sendable {
    private let workerQueue = DispatchQueue(label: "com.songh.deskbridge.ambient-camera", qos: .utility)
    private var scheduledWorkItem: DispatchWorkItem?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    private var isRunning = false
    private var isScreenAsleep = false
    private var isSampling = false
    private var baseIntervalSeconds = 60
    private var samplingMode: AmbientSamplingMode = .adaptiveBackoff
    private var preferredCameraUniqueID: String?
    private var calibration: CameraCalibrationProfile?
    private var sampleHandler: (@Sendable (Result<AmbientLightReading, Error>) -> Void)?
    private var stableStreak = 0

    init() {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.workerQueue.async {
                self?.isScreenAsleep = true
                self?.scheduledWorkItem?.cancel()
                self?.scheduledWorkItem = nil
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.workerQueue.async {
                guard let self else { return }
                self.isScreenAsleep = false
                self.stableStreak = 0
                guard self.isRunning else { return }
                self.scheduleNextSample(delaySeconds: 2.5)
            }
        }
    }

    deinit {
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        stop()
    }

    static func availableCameras(includeContinuity: Bool = false) -> [CameraDeviceInfo] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        return session.devices.compactMap { device in
            let isCont = (device.deviceType == .continuityCamera)
                || device.modelID.localizedCaseInsensitiveContains("iPhone")
                || device.modelID.localizedCaseInsensitiveContains("iPad")
            if !includeContinuity && isCont {
                return nil
            }
            return CameraDeviceInfo(
                uniqueID: device.uniqueID,
                localizedName: device.localizedName,
                isContinuityOrPhone: isCont
            )
        }
    }

    static func authorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .video)
    }

    static func requestAccess() async -> Bool {
        let status = authorizationStatus()
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    func start(
        intervalSeconds: Int,
        mode: AmbientSamplingMode = .adaptiveBackoff,
        preferredCameraUniqueID: String?,
        calibration: CameraCalibrationProfile? = nil,
        onSample: @escaping @Sendable (Result<AmbientLightReading, Error>) -> Void
    ) {
        workerQueue.async { [weak self] in
            guard let self else { return }
            self.scheduledWorkItem?.cancel()
            self.scheduledWorkItem = nil
            self.isRunning = true
            self.baseIntervalSeconds = max(15, min(intervalSeconds, 600))
            self.samplingMode = mode
            self.preferredCameraUniqueID = preferredCameraUniqueID
            self.calibration = calibration
            self.sampleHandler = onSample
            self.stableStreak = 0

            guard !self.isScreenAsleep else { return }
            self.executeSingleSample(
                preferredCameraUniqueID: preferredCameraUniqueID,
                calibration: calibration,
                timeoutSeconds: 5.5,
                onSample: onSample
            )
            if mode == .adaptiveBackoff {
                self.scheduleNextSample(delaySeconds: Double(self.nextBackoffIntervalSeconds()))
            }
        }
    }

    func updateCalibration(_ calibration: CameraCalibrationProfile?) {
        workerQueue.async { [weak self] in
            self?.calibration = calibration
        }
    }

    func reportStability(changed: Bool) {
        workerQueue.async { [weak self] in
            guard let self, self.isRunning, self.samplingMode == .adaptiveBackoff else { return }
            if changed {
                self.stableStreak = 0
            } else {
                self.stableStreak = min(self.stableStreak + 1, 6)
            }
            if !self.isScreenAsleep {
                self.scheduleNextSample(delaySeconds: Double(self.nextBackoffIntervalSeconds()))
            }
        }
    }

    func stop() {
        workerQueue.async { [weak self] in
            guard let self else { return }
            self.isRunning = false
            self.scheduledWorkItem?.cancel()
            self.scheduledWorkItem = nil
            self.sampleHandler = nil
            self.stableStreak = 0
        }
    }

    func sampleOnce(
        preferredCameraUniqueID: String?,
        calibration: CameraCalibrationProfile? = nil,
        completion: @escaping @Sendable (Result<AmbientLightReading, Error>) -> Void
    ) {
        workerQueue.async { [weak self] in
            self?.executeSingleSample(
                preferredCameraUniqueID: preferredCameraUniqueID,
                calibration: calibration ?? self?.calibration,
                timeoutSeconds: 5.5,
                onSample: completion
            )
        }
    }

    func calibrateNeutralBaseline(
        preferredCameraUniqueID: String?,
        completion: @escaping @Sendable (Result<CameraCalibrationProfile, Error>) -> Void
    ) {
        workerQueue.async { [weak self] in
            guard let self else { return }
            guard !self.isSampling else { return }
            self.isSampling = true
            defer { self.isSampling = false }

            guard Self.authorizationStatus() == .authorized else {
                DispatchQueue.main.async { completion(.failure(AmbientCameraError.permissionDenied)) }
                return
            }

            let cameras = Self.availableCameras(includeContinuity: false)
            let chosenInfo: CameraDeviceInfo? = {
                if let preferredCameraUniqueID,
                   let exact = cameras.first(where: { $0.uniqueID == preferredCameraUniqueID }) {
                    return exact
                }
                return cameras.first
            }()

            guard let chosenInfo, let device = AVCaptureDevice(uniqueID: chosenInfo.uniqueID) else {
                DispatchQueue.main.async { completion(.failure(AmbientCameraError.noPhysicalCamera)) }
                return
            }

            let rawResult = self.captureConvergedReading(from: device, calibration: nil, timeoutSeconds: 7.0)
            switch rawResult {
            case .success(let reading):
                let avg = max((reading.rawR + reading.rawG + reading.rawB) / 3.0, 0.05)
                let gainR = min(max(avg / max(reading.rawR, 0.05), 0.65), 1.45)
                let gainG = min(max(avg / max(reading.rawG, 0.05), 0.65), 1.45)
                let gainB = min(max(avg / max(reading.rawB, 0.05), 0.65), 1.45)
                let profile = CameraCalibrationProfile(
                    cameraUniqueID: chosenInfo.uniqueID,
                    gainR: gainR,
                    gainG: gainG,
                    gainB: gainB,
                    referenceLuma: reading.luma
                )
                self.calibration = profile
                DispatchQueue.main.async { completion(.success(profile)) }
            case .failure(let error):
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    private func nextBackoffIntervalSeconds() -> Int {
        let multiplier: Int
        switch stableStreak {
        case 0: multiplier = 1
        case 1: multiplier = 2
        default: multiplier = 4
        }
        return min(baseIntervalSeconds * multiplier, 600)
    }

    private func scheduleNextSample(delaySeconds: TimeInterval) {
        scheduledWorkItem?.cancel()
        guard isRunning, !isScreenAsleep else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning, !self.isScreenAsleep, let handler = self.sampleHandler else { return }
            self.executeSingleSample(
                preferredCameraUniqueID: self.preferredCameraUniqueID,
                calibration: self.calibration,
                timeoutSeconds: 5.5,
                onSample: handler
            )
            if self.samplingMode == .adaptiveBackoff {
                self.scheduleNextSample(delaySeconds: Double(self.nextBackoffIntervalSeconds()))
            }
        }
        scheduledWorkItem = work
        workerQueue.asyncAfter(deadline: .now() + max(2.0, delaySeconds), execute: work)
    }

    private func executeSingleSample(
        preferredCameraUniqueID: String?,
        calibration: CameraCalibrationProfile?,
        timeoutSeconds: TimeInterval,
        onSample: @escaping @Sendable (Result<AmbientLightReading, Error>) -> Void
    ) {
        guard !isSampling else { return }
        isSampling = true
        defer { isSampling = false }

        guard Self.authorizationStatus() == .authorized else {
            DispatchQueue.main.async { onSample(.failure(AmbientCameraError.permissionDenied)) }
            return
        }

        let cameras = Self.availableCameras(includeContinuity: false)
        let chosenInfo: CameraDeviceInfo? = {
            if let preferredCameraUniqueID,
               let exact = cameras.first(where: { $0.uniqueID == preferredCameraUniqueID }) {
                return exact
            }
            return cameras.first
        }()

        guard let chosenInfo, let device = AVCaptureDevice(uniqueID: chosenInfo.uniqueID) else {
            DispatchQueue.main.async { onSample(.failure(AmbientCameraError.noPhysicalCamera)) }
            return
        }

        let activeCalibration: CameraCalibrationProfile? = {
            guard let calibration else { return nil }
            if calibration.cameraUniqueID.isEmpty || calibration.cameraUniqueID == chosenInfo.uniqueID {
                return calibration
            }
            return nil
        }()

        let result = captureConvergedReading(
            from: device,
            calibration: activeCalibration,
            timeoutSeconds: timeoutSeconds
        )
        DispatchQueue.main.async {
            onSample(result)
        }
    }

    private func captureConvergedReading(
        from device: AVCaptureDevice,
        calibration: CameraCalibrationProfile?,
        timeoutSeconds: TimeInterval
    ) -> Result<AmbientLightReading, Error> {
        let session = AVCaptureSession()
        session.beginConfiguration()
        if session.canSetSessionPreset(.low) {
            session.sessionPreset = .low
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                return .failure(AmbientCameraError.noPhysicalCamera)
            }
            session.addInput(input)
        } catch {
            session.commitConfiguration()
            return .failure(error)
        }

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ]
        output.alwaysDiscardsLateVideoFrames = true

        let semaphore = DispatchSemaphore(value: 0)
        let delegate = ConvergedTopLightDelegate(skipColdFrames: 2, calibration: calibration) {
            semaphore.signal()
        }
        let sampleQueue = DispatchQueue(label: "com.songh.deskbridge.camera-frame")
        output.setSampleBufferDelegate(delegate, queue: sampleQueue)

        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return .failure(AmbientCameraError.noPhysicalCamera)
        }
        session.addOutput(output)
        session.commitConfiguration()

        session.startRunning()
        _ = semaphore.wait(timeout: .now() + timeoutSeconds)
        output.setSampleBufferDelegate(nil, queue: nil)
        session.stopRunning()

        guard let reading = delegate.finalReading() else {
            return .failure(AmbientCameraError.captureTimedOut)
        }
        return .success(reading)
    }

    /// 曝光收敛 + 顶光边缘加权采样代理：
    /// - 跳过冷启动前 2 帧，兼容低帧率 USB 摄像头；
    /// - 上部 35% 顶光区域权重 3.0，左右 15% 边缘权重 1.5，中心屏幕反光/人脸区域仅权重 0.4；
    /// - 自动过滤纯白过曝与死黑噪点，并在相邻两帧亮度收敛时立即结束采样释放摄像头。
    private final class ConvergedTopLightDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let skipColdFrames: Int
        private let calibration: CameraCalibrationProfile?
        private let onConverged: () -> Void

        private var frameCount = 0
        private var finished = false
        private var samples: [(r: Double, g: Double, b: Double, luma: Double)] = []
        private var stableFrames = 0

        init(
            skipColdFrames: Int,
            calibration: CameraCalibrationProfile?,
            onConverged: @escaping () -> Void
        ) {
            self.skipColdFrames = skipColdFrames
            self.calibration = calibration
            self.onConverged = onConverged
        }

        func finalReading() -> AmbientLightReading? {
            lock.lock()
            defer { lock.unlock() }
            guard !samples.isEmpty else { return nil }
            let tail = samples.suffix(2)
            let count = Double(tail.count)
            let meanR = tail.reduce(0.0) { $0 + $1.r } / count
            let meanG = tail.reduce(0.0) { $0 + $1.g } / count
            let meanB = tail.reduce(0.0) { $0 + $1.b } / count
            return AmbientLightReading.fromRGB(meanR: meanR, meanG: meanG, meanB: meanB, calibration: calibration)
        }

        func captureOutput(
            _ output: AVCaptureOutput,
            didOutput sampleBuffer: CMSampleBuffer,
            from connection: AVCaptureConnection
        ) {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return }
            frameCount += 1
            guard frameCount > skipColdFrames,
                  let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                return
            }

            guard let stats = sampleWeightedRGB(imageBuffer: imageBuffer) else {
                return
            }
            let luma = 0.2126 * stats.r + 0.7152 * stats.g + 0.0722 * stats.b
            if let prev = samples.last {
                if abs(luma - prev.luma) < 0.018 {
                    stableFrames += 1
                } else {
                    stableFrames = 0
                }
            }
            samples.append((r: stats.r, g: stats.g, b: stats.b, luma: luma))

            // 低帧率设备最多等待约 5 帧有效帧，或者连续 2 次曝光收敛即完成
            if (samples.count >= 3 && stableFrames >= 1) || samples.count >= 5 {
                finished = true
                onConverged()
            }
        }

        private func sampleWeightedRGB(imageBuffer: CVImageBuffer) -> (r: Double, g: Double, b: Double)? {
            CVPixelBufferLockBaseAddress(imageBuffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(imageBuffer, .readOnly) }

            let width = CVPixelBufferGetWidth(imageBuffer)
            let height = CVPixelBufferGetHeight(imageBuffer)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(imageBuffer)
            guard let base = CVPixelBufferGetBaseAddress(imageBuffer), width > 0, height > 0 else {
                return nil
            }

            let stepY = max(1, height / 48)
            let stepX = max(1, width / 64)
            let topCutoff = Int(Double(height) * 0.35)
            let leftCutoff = Int(Double(width) * 0.15)
            let rightCutoff = Int(Double(width) * 0.85)

            var filteredR = 0.0
            var filteredG = 0.0
            var filteredB = 0.0
            var filteredWeight = 0.0

            var allR = 0.0
            var allG = 0.0
            var allB = 0.0
            var allWeight = 0.0

            let ptr = base.assumingMemoryBound(to: UInt8.self)
            var y = 0
            while y < height {
                let row = ptr.advanced(by: y * bytesPerRow)
                let isTopZone = y < topCutoff
                var x = 0
                while x < width {
                    let px = x * 4
                    let b = Double(row[px]) / 255.0
                    let g = Double(row[px + 1]) / 255.0
                    let r = Double(row[px + 2]) / 255.0
                    let isEdgeZone = x < leftCutoff || x > rightCutoff
                    let weight = isTopZone ? 3.0 : (isEdgeZone ? 1.5 : 0.4)

                    allR += r * weight
                    allG += g * weight
                    allB += b * weight
                    allWeight += weight

                    let peak = max(r, max(g, b))
                    if peak >= 0.03 && peak <= 0.96 {
                        filteredR += r * weight
                        filteredG += g * weight
                        filteredB += b * weight
                        filteredWeight += weight
                    }
                    x += stepX
                }
                y += stepY
            }

            if filteredWeight >= allWeight * 0.12 && filteredWeight > 0 {
                return (filteredR / filteredWeight, filteredG / filteredWeight, filteredB / filteredWeight)
            }
            guard allWeight > 0 else { return nil }
            return (allR / allWeight, allG / allWeight, allB / allWeight)
        }
    }
}
