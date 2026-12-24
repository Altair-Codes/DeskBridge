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
    private var cachedHelperStatus: (value: FanHelperStatus, expiresAt: TimeInterval)?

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
                self.smoothedSensorTemps.removeAll()
                self.sensorFailureCounts.removeAll()
                self.lastAppliedModes.removeAll()
                self.fanEngagedStates.removeAll()
            }

            let needsActiveLoop = self.capability.isFanControlSupported && preference.hasAnyActiveManualMode(fanCount: self.initialFanCount)
            let shouldPoll = isUIVisible || needsActiveLoop

            if shouldPoll {
                self.startTimerIfNeeded()
                if forceEvaluate || isUIVisible {
                    self.tick(allowWrites: true, refreshSnapshot: true)
                }
            } else {
                self.stopTimer()
                if forceEvaluate {
                    self.tick(allowWrites: true, refreshSnapshot: true)
                }
                self.smoothedSensorTemps.removeAll()
                self.sensorReader.resetIOHID()
                self.smc.close()
            }
        }
    }

    func refreshNow() {
        queue.async { [weak self] in
            self?.tick(allowWrites: true, refreshSnapshot: true)
        }
    }

    func handleSystemWake() {
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            self.lastAppliedRPMs.removeAll()
            self.lastAppliedModes.removeAll()
            self.lastAppliedEngaged.removeAll()
            self.smoothedSensorTemps.removeAll()
            self.sensorReader.resetIOHID()
            self.tick(allowWrites: true, refreshSnapshot: true)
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
                self.tick(allowWrites: true, refreshSnapshot: true)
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
                self.tick(allowWrites: false, refreshSnapshot: true)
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
            sensorReader.resetIOHID()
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

    private func helperStatus(forceRefresh: Bool) -> FanHelperStatus {
        let now = ProcessInfo.processInfo.systemUptime
        if !forceRefresh, let cachedHelperStatus, now < cachedHelperStatus.expiresAt {
            return cachedHelperStatus.value
        }
        let status = helperClient.inspectStatus(capability: capability)
        cachedHelperStatus = status.isReady ? (status, now + 60) : nil
        return status
    }

    private func tick(allowWrites: Bool, refreshSnapshot: Bool = false) {
        let publishSnapshot = isUIVisible || refreshSnapshot
        let controlsFans = capability.isFanControlSupported && preference.hasAnyActiveManualMode(fanCount: initialFanCount)
        guard publishSnapshot || controlsFans else { return }

        let sensors: [TemperatureSensorReading]
        if isUIVisible {
            sensors = sensorReader.readAll(smc: smc)
        } else if controlsFans {
            let sensorIDs = preference.fanModes.values.compactMap { mode -> String? in
                if case .sensorBased(let id, _, _, _, _) = mode { return id }
                return nil
            }
            sensors = sensorReader.readForControl(smc: smc, sensorIDs: Set(sensorIDs))
        } else {
            sensors = []
        }
        let fans = capability.isFanControlSupported ? smc.readFans() : []
        let helperStatus = self.helperStatus(forceRefresh: publishSnapshot)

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

        var warningMessage: String?
        var liveFans: [FanLiveStatus] = []
        var anyManualActive = false

        for fan in fans {
            let mode = capability.isFanControlSupported ? preference.mode(forFanIndex: fan.index) : .auto
            var failureTicks = sensorFailureCounts[fan.index] ?? 0
            var sensorTemp: Double?

            if case .sensorBased(let sensorID, _, _, _, _) = mode {
                if let raw = rawTempsByID[sensorID] {
                    sensorTemp = smoothedSensorTemps[sensorID] ?? raw
                    failureTicks = 0
                } else {
                    smoothedSensorTemps.removeValue(forKey: sensorID)
                    failureTicks = min(failureTicks + 1, FanControlCurveMath.maxSensorFailureTicks)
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
                            cachedHelperStatus = nil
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
                                cachedHelperStatus = nil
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
                            cachedHelperStatus = nil
                            warningMessage = error.localizedDescription
                        }
                    }
                }
            }

            if publishSnapshot {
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
        }

        if capability.isFanControlSupported && allowWrites && helperStatus.isReady && anyManualActive {
            do {
                try helperClient.sendHeartbeat()
            } catch {
                cachedHelperStatus = nil
                if warningMessage == nil { warningMessage = error.localizedDescription }
            }
        }

        guard publishSnapshot else { return }
        let snapshot = FanThermalSnapshot(
            modelIdentifier: modelIdentifier,
            productName: productName,
            capability: capability,
            helperStatus: helperStatus,
            fans: liveFans,
            sensors: sensors,
            cpuAverageC: sensors.first(where: { $0.id == ThermalSensorID.cpuAverage })?.temperatureC,
            gpuAverageC: sensors.first(where: { $0.id == ThermalSensorID.gpuAverage })?.temperatureC,
            lastUpdatedAt: Date(),
            warningMessage: warningMessage
        )
        onSnapshot(snapshot)
    }
}
