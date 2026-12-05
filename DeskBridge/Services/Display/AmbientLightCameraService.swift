@preconcurrency import AVFoundation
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

/// 摄像头低频瞬时环境光采样服务：每次仅抓拍单帧均值 RGB（约 0.3 秒）后立即关闭 `AVCaptureSession`，不常亮绿灯、零图像留存。
final class AmbientLightCameraService: @unchecked Sendable {
    private let workerQueue = DispatchQueue(label: "com.songh.deskbridge.ambient-camera", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var isSampling = false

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
        preferredCameraUniqueID: String?,
        onSample: @escaping @Sendable (Result<AmbientLightReading, Error>) -> Void
    ) {
        stop()
        let interval = max(10, min(intervalSeconds, 300))

        // 先执行一次首帧采样，随后按设定间隔低频触发
        triggerSingleSample(preferredCameraUniqueID: preferredCameraUniqueID, onSample: onSample)

        let source = DispatchSource.makeTimerSource(queue: workerQueue)
        source.schedule(deadline: .now() + .seconds(interval), repeating: .seconds(interval), leeway: .seconds(2))
        source.setEventHandler { [weak self] in
            self?.triggerSingleSample(preferredCameraUniqueID: preferredCameraUniqueID, onSample: onSample)
        }
        timer = source
        source.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func sampleOnce(
        preferredCameraUniqueID: String?,
        completion: @escaping @Sendable (Result<AmbientLightReading, Error>) -> Void
    ) {
        workerQueue.async { [weak self] in
            self?.triggerSingleSample(preferredCameraUniqueID: preferredCameraUniqueID, onSample: completion)
        }
    }

    private func triggerSingleSample(
        preferredCameraUniqueID: String?,
        onSample: @escaping @Sendable (Result<AmbientLightReading, Error>) -> Void
    ) {
        workerQueue.async { [weak self] in
            guard let self, !self.isSampling else { return }
            self.isSampling = true
            defer { self.isSampling = false }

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

            let result = self.captureOneMeanReading(from: device)
            DispatchQueue.main.async {
                onSample(result)
            }
        }
    }

    private func captureOneMeanReading(from device: AVCaptureDevice) -> Result<AmbientLightReading, Error> {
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
        let delegate = SingleFrameDelegate(skipFrames: 3) { _ in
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
        let waitResult = semaphore.wait(timeout: .now() + 2.5)
        output.setSampleBufferDelegate(nil, queue: nil)
        session.stopRunning()

        guard waitResult == .success, let reading = delegate.reading else {
            return .failure(AmbientCameraError.captureTimedOut)
        }
        return .success(reading)
    }

    private final class SingleFrameDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let skipFrames: Int
        private var frameCount = 0
        private var finished = false
        private let onFinished: (AmbientLightReading?) -> Void
        var reading: AmbientLightReading?

        init(skipFrames: Int, onFinished: @escaping (AmbientLightReading?) -> Void) {
            self.skipFrames = skipFrames
            self.onFinished = onFinished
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
            guard frameCount > skipFrames,
                  let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                return
            }

            CVPixelBufferLockBaseAddress(imageBuffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(imageBuffer, .readOnly) }

            let width = CVPixelBufferGetWidth(imageBuffer)
            let height = CVPixelBufferGetHeight(imageBuffer)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(imageBuffer)
            guard let base = CVPixelBufferGetBaseAddress(imageBuffer), width > 0, height > 0 else {
                return
            }

            let stepY = max(1, height / 48)
            let stepX = max(1, width / 64)
            var sumR: Double = 0
            var sumG: Double = 0
            var sumB: Double = 0
            var samples = 0

            let ptr = base.assumingMemoryBound(to: UInt8.self)
            var y = 0
            while y < height {
                let row = ptr.advanced(by: y * bytesPerRow)
                var x = 0
                while x < width {
                    let px = x * 4
                    sumB += Double(row[px]) / 255.0
                    sumG += Double(row[px + 1]) / 255.0
                    sumR += Double(row[px + 2]) / 255.0
                    samples += 1
                    x += stepX
                }
                y += stepY
            }

            guard samples > 0 else { return }
            let reading = AmbientLightReading.fromRGB(
                meanR: sumR / Double(samples),
                meanG: sumG / Double(samples),
                meanB: sumB / Double(samples)
            )
            self.reading = reading
            finished = true
            onFinished(reading)
        }
    }
}
