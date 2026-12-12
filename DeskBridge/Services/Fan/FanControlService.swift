import Foundation

final class FanControlService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.songh.deskbridge.fancontrol", qos: .utility)
    private let smc = SMCClient()
    private let sensorReader = TemperatureSensorReader()
    private let helperClient = FanHelperClient()

    private let modelIdentifier: String
    private let productName: String
    private let initialFanCount: Int
    let capability: MacThermalCapability

    private var timer: DispatchSourceTimer?
    private var preference = FanControlPreference()
    private var isUIVisible = false
    private var hasControlledFansInSession = false

    private var smoothedSensorTemps: [String: Double] = [:]
    private var sensorFailureCounts: [Int: Int] = [:]
    private var lastAppliedRPMs: [Int: Double] = [:]
    private var lastAppliedModes: [Int: FanControlMode] = [:]
    private var fanEngagedStates: [Int: Bool] = [:]
    private var lastAppliedEngaged: [Int: Bool] = [:]

    private let onSnapshot: @Sendable (FanThermalSnapshot) -> Void

    init(onSnapshot: @escaping @Sendable (FanThermalSnapshot) -> Void) {
        self.onSnapshot = onSnapshot
        self.modelIdentifier = MacHardwareIdentityReader.modelIdentifier()
        self.productName = MacHardwareIdentityReader.productName()
        self.initialFanCount = smc.readFanCount()
        self.capability = MacThermalClassifier.classify(
            modelIdentifier: modelIdentifier,
            productName: productName,
            fanCount: initialFanCount
        )
    }

    func updateState(preference: FanControlPreference, isUIVisible: Bool, forceEvaluate: Bool = false) {
        queue.async { [weak self] in
            guard let self else { return }
            let previousPref = self.preference
            self.preference = preference
            self.isUIVisible = isUIVisible

            if previousPref.fanModes != preference.fanModes {
                self.sensorFailureCounts.removeAll()
                self.lastAppliedModes.removeAll()
                self.fanEngagedStates.removeAll()
            }

            let needsActiveLoop = self.capability.isFanControlSupported && preference.hasAnyActiveManualMode(fanCount: self.initialFanCount)
            let shouldPoll = isUIVisible || needsActiveLoop

            if shouldPoll {
                self.startTimerIfNeeded()
                if forceEvaluate || isUIVisible {
                    self.tick(allowWrites: true)
                }
            } else {
                self.stopTimer()
                if forceEvaluate {
                    self.tick(allowWrites: true)
                }
            }
        }
    }

    func refreshNow() {
        queue.async { [weak self] in
            self?.tick(allowWrites: true)
        }
    }

    func handleSystemWake() {
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            self.lastAppliedRPMs.removeAll()
            self.lastAppliedModes.removeAll()
            self.lastAppliedEngaged.removeAll()
            self.tick(allowWrites: true)
        }
    }

    func installHelper() async throws {
        guard capability.isFanControlSupported else { return }
        try await helperClient.installHelper()
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.lastAppliedRPMs.removeAll()
                self.lastAppliedModes.removeAll()
                self.tick(allowWrites: true)
                continuation.resume()
            }
        }
    }

    func uninstallHelper() async throws {
        guard capability.isFanControlSupported else { return }
        try await helperClient.uninstallHelper()
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.hasControlledFansInSession = false
                self.lastAppliedRPMs.removeAll()
                self.lastAppliedModes.removeAll()
                self.tick(allowWrites: false)
                continuation.resume()
            }
        }
    }

    func shutdown(restoreAuto: Bool) {
        queue.sync {
            stopTimer()
            if capability.isFanControlSupported && restoreAuto && hasControlledFansInSession {
                try? helperClient.restoreAllAuto()
                hasControlledFansInSession = false
            }
            smc.close()
        }
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + 2.0, repeating: 2.0, leeway: .milliseconds(300))
        source.setEventHandler { [weak self] in
            self?.tick(allowWrites: true)
        }
        source.resume()
        timer = source
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func tick(allowWrites: Bool) {
        let sensors = sensorReader.readAll(smc: smc)
        let fans = capability.isFanControlSupported ? smc.readFans() : []
        let helperStatus = helperClient.inspectStatus(capability: capability)

        var rawTempsByID: [String: Double] = [:]
        var maxCoreTempC: Double?
        for sensor in sensors {
            rawTempsByID[sensor.id] = sensor.temperatureC
            let prev = smoothedSensorTemps[sensor.id]
            smoothedSensorTemps[sensor.id] = FanControlCurveMath.smoothTemperature(previous: prev, current: sensor.temperatureC)
            if sensor.category == .cpu {
                maxCoreTempC = max(maxCoreTempC ?? sensor.temperatureC, sensor.temperatureC)
            }
        }

        let cpuAvg = sensors.first(where: { $0.id == ThermalSensorID.cpuAverage })?.temperatureC
        let gpuAvg = sensors.first(where: { $0.id == ThermalSensorID.gpuAverage })?.temperatureC

        var warningMessage: String?
        var liveFans: [FanLiveStatus] = []
        var anyManualActive = false

        for fan in fans {
            let mode = capability.isFanControlSupported ? preference.mode(forFanIndex: fan.index) : .auto
            var failureTicks = sensorFailureCounts[fan.index] ?? 0
            var sensorTemp: Double?

            if case .sensorBased(let sensorID, _, _, _, _) = mode {
                if let smoothed = smoothedSensorTemps[sensorID] ?? rawTempsByID[sensorID] {
                    sensorTemp = smoothed
                    failureTicks = 0
                } else {
                    failureTicks += 1
                }
                sensorFailureCounts[fan.index] = failureTicks
            } else {
                sensorFailureCounts[fan.index] = 0
            }

            let wasEngaged = fanEngagedStates[fan.index] ?? false
            let decision = FanControlCurveMath.computeTargetRPM(
                mode: mode,
                minRPM: fan.minRPM,
                maxRPM: fan.maxRPM,
                sensorTempC: sensorTemp,
                maxCoreTempC: maxCoreTempC,
                sensorFailureTicks: failureTicks,
                wasEngaged: wasEngaged
            )
            fanEngagedStates[fan.index] = (decision.targetRPM != nil)

            if let reason = decision.safetyReason {
                warningMessage = reason
            }

            if capability.isFanControlSupported && allowWrites && helperStatus.isReady {
                let prevMode = lastAppliedModes[fan.index]
                let modeChanged = prevMode != mode

                if let targetRPM = decision.targetRPM {
                    anyManualActive = true
                    let rampAnchor = lastAppliedRPMs[fan.index] ?? max(fan.minRPM, fan.currentRPM)
                    let rampedRPM = FanControlCurveMath.stepTowardTargetRPM(
                        currentRPM: rampAnchor,
                        targetRPM: targetRPM,
                        minRPM: fan.minRPM,
                        maxRPM: fan.maxRPM,
                        isSafetyOverride: decision.isSafetyOverride
                    )
                    let reachedFinalTarget = abs(rampedRPM - targetRPM) < 1.0 && abs((lastAppliedRPMs[fan.index] ?? -1) - targetRPM) >= 1.0
                    let needsWrite = modeChanged || !fan.isHardwareManual || reachedFinalTarget || FanControlCurveMath.shouldCommitRPMWrite(
                        targetRPM: rampedRPM,
                        lastAppliedRPM: lastAppliedRPMs[fan.index],
                        minRPM: fan.minRPM,
                        maxRPM: fan.maxRPM
                    )
                    if needsWrite {
                        do {
                            try helperClient.setFanRPM(fanIndex: fan.index, rpm: rampedRPM)
                            lastAppliedRPMs[fan.index] = rampedRPM
                            lastAppliedModes[fan.index] = mode
                            lastAppliedEngaged[fan.index] = true
                            hasControlledFansInSession = true
                        } catch {
                            warningMessage = error.localizedDescription
                        }
                    }
                } else {
                    let wasAppliedEngaged = lastAppliedEngaged[fan.index] ?? false
                    if decision.isStandbyBelowStart {
                        // 未达起转温度：释放给系统原生静默（0 RPM）
                        if wasAppliedEngaged || fan.isHardwareManual || modeChanged {
                            do {
                                try helperClient.setFanAuto(fanIndex: fan.index)
                                lastAppliedRPMs.removeValue(forKey: fan.index)
                                lastAppliedModes[fan.index] = mode
                                lastAppliedEngaged[fan.index] = false
                            } catch {
                                warningMessage = error.localizedDescription
                            }
                        }
                    } else if wasAppliedEngaged || (modeChanged && hasControlledFansInSession) || (hasControlledFansInSession && fan.isHardwareManual) {
                        do {
                            try helperClient.setFanAuto(fanIndex: fan.index)
                            lastAppliedRPMs.removeValue(forKey: fan.index)
                            lastAppliedModes[fan.index] = .auto
                            lastAppliedEngaged[fan.index] = false
                        } catch {
                            warningMessage = error.localizedDescription
                        }
                    }
                }
            }

            liveFans.append(
                FanLiveStatus(
                    hardware: fan,
                    mode: mode,
                    computedTargetRPM: decision.targetRPM,
                    isStandbyBelowStart: decision.isStandbyBelowStart,
                    safetyOverrideReason: decision.safetyReason
                )
            )
        }

        if capability.isFanControlSupported && allowWrites && helperStatus.isReady && anyManualActive {
            helperClient.sendHeartbeat()
        }

        let snapshot = FanThermalSnapshot(
            modelIdentifier: modelIdentifier,
            productName: productName,
            capability: capability,
            helperStatus: helperStatus,
            fans: liveFans,
            sensors: sensors,
            cpuAverageC: cpuAvg,
            gpuAverageC: gpuAvg,
            lastUpdatedAt: Date(),
            warningMessage: warningMessage
        )
        onSnapshot(snapshot)
    }
}
