import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os

final class MouseScrollController {
    private static let syntheticMarker: Int64 = 0x4442_5343

    private struct SharedState {
        var preference: MouseScrollPreference
        var frontmostBundleID: String?
        var smoothState = SmoothScrollState()
        var timerRunning = false
        var lastTickTime: CFAbsoluteTime = 0
        var activeFlagsRaw: UInt64 = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: SharedState(preference: MouseScrollPreference()))
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var animationTimer: DispatchSourceTimer?
    private var workspaceObserver: NSObjectProtocol?
    private let timerQueue = DispatchQueue(label: "com.songh.deskbridge.mouse.scroll", qos: .userInitiated)

    var isTapActive: Bool { eventTap != nil }

    init() {
        let initialBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        lock.withLock { state in
            state.frontmostBundleID = initialBundleID
        }

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.lock.withLock { state in
                state.frontmostBundleID = app?.bundleIdentifier
            }
        }
    }

    deinit {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
        shutdown()
    }

    static func hasAccessibilityPermission() -> Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    static func requestAccessibilityPermission() -> Bool {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func runningRegularApps() -> [(name: String, bundleID: String)] {
        var seen = Set<String>()
        var items: [(name: String, bundleID: String)] = []
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  let bundleID = app.bundleIdentifier,
                  bundleID != Bundle.main.bundleIdentifier,
                  seen.insert(bundleID).inserted else {
                continue
            }
            let name = app.localizedName ?? bundleID
            items.append((name: name, bundleID: bundleID))
        }
        return items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @discardableResult
    func apply(preference: MouseScrollPreference) -> Bool {
        lock.withLock { state in
            state.preference = preference
            if !preference.enabled || !preference.smoothScrolling {
                state.smoothState.reset()
            }
        }

        guard preference.enabled else {
            stopEngine()
            return true
        }

        guard Self.hasAccessibilityPermission() else {
            stopEngine()
            return false
        }

        return ensureTapRunning()
    }

    func shutdown() {
        stopEngine()
    }

    private func ensureTapRunning() -> Bool {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
            return true
        }

        // 仅订阅鼠标滚轮事件，绝不监听任何键盘按键事件。
        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.eventTapCallback,
            userInfo: refcon
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
        return true
    }

    private func stopEngine() {
        stopTimer()
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        lock.withLock { state in
            state.smoothState.reset()
        }
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, refcon in
        guard let refcon else { return Unmanaged.passUnretained(event) }
        let controller = Unmanaged<MouseScrollController>.fromOpaque(refcon).takeUnretainedValue()
        return controller.handleEvent(type: type, event: event)
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .scrollWheel else {
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker {
            return Unmanaged.passUnretained(event)
        }

        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        // 仅跳过触控板与 Magic Mouse 的原生手势；无相位标志的高精度连续外接鼠标仍可接管。
        if isContinuous && (scrollPhase != 0 || momentumPhase != 0) {
            return Unmanaged.passUnretained(event)
        }

        let deltaY = event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
        let deltaX = event.getDoubleValueField(.scrollWheelEventDeltaAxis2)
        let pointDeltaY = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        let pointDeltaX = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
        if deltaX == 0 && deltaY == 0 && pointDeltaX == 0 && pointDeltaY == 0 {
            return Unmanaged.passUnretained(event)
        }

        let isShift = event.flags.contains(.maskShift)
        let isZoomModifier = event.flags.contains(.maskCommand) || event.flags.contains(.maskControl)
        let preservedFlagsRaw = event.flags.rawValue

        enum Action {
            case passthrough
            case direct(dx: Double, dy: Double)
            case startTimer
        }

        let action: Action = lock.withLock { state in
            let input = MouseScrollInput(
                deltaY: deltaY,
                deltaX: deltaX,
                isContinuous: isContinuous,
                isShiftPressed: isShift,
                frontmostBundleID: state.frontmostBundleID,
                scrollPhase: scrollPhase,
                momentumPhase: momentumPhase,
                pointDeltaX: pointDeltaX,
                pointDeltaY: pointDeltaY,
                isZoomModifierPressed: isZoomModifier
            )
            let decision = MouseScrollEngine.decide(input: input, preference: state.preference)
            switch decision {
            case .passthrough:
                return .passthrough
            case .direct(let dx, let dy):
                return .direct(dx: dx, dy: dy)
            case .smoothImpulse(let dx, let dy):
                state.activeFlagsRaw = preservedFlagsRaw
                state.smoothState.addImpulse(dx: dx, dy: dy)
                if !state.timerRunning {
                    state.timerRunning = true
                    state.lastTickTime = CFAbsoluteTimeGetCurrent()
                    return .startTimer
                }
                return .direct(dx: .nan, dy: .nan) // sentinel meaning swallowed by smooth queue
            }
        }

        switch action {
        case .passthrough:
            return Unmanaged.passUnretained(event)
        case .direct(let dx, let dy):
            if dx.isNaN {
                return nil
            }
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(dy.rounded()))
            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(dx.rounded()))
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: dy)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: dx)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy * 10.0)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx * 10.0)
            return Unmanaged.passUnretained(event)
        case .startTimer:
            ensureTimerRunning()
            return nil
        }
    }

    private func ensureTimerRunning() {
        timerQueue.async { [weak self] in
            guard let self else { return }
            guard self.animationTimer == nil else { return }
            let shouldRun = self.lock.withLock { $0.timerRunning }
            guard shouldRun else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.timerQueue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(12), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in
                self?.stepSmoothAnimation()
            }
            self.animationTimer = timer
            timer.resume()
        }
    }

    private func stopTimer() {
        timerQueue.async { [weak self] in
            self?.cancelTimerAndResetFlagOnQueue()
        }
    }

    private func cancelTimerAndResetFlagOnQueue() {
        animationTimer?.cancel()
        animationTimer = nil
        lock.withLock { state in
            state.timerRunning = false
        }
    }

    private func stepSmoothAnimation() {
        autoreleasepool {
            let now = CFAbsoluteTimeGetCurrent()
            let (stepResult, shouldCancelTimer, flagsRaw): (SmoothScrollStep, Bool, UInt64) = lock.withLock { state in
                let dt = min(max(now - state.lastTickTime, 0.002), 0.05)
                state.lastTickTime = now
                let result = state.smoothState.step(dt: dt, durationMs: state.preference.smoothDurationMs)
                if result.isFinished {
                    state.timerRunning = false
                    return (result, true, state.activeFlagsRaw)
                }
                return (result, false, state.activeFlagsRaw)
            }

            if stepResult.emitIntX != 0 || stepResult.emitIntY != 0 || abs(stepResult.dx) >= 0.05 || abs(stepResult.dy) >= 0.05 {
                if let synthetic = CGEvent(
                    scrollWheelEvent2Source: nil,
                    units: .pixel,
                    wheelCount: 2,
                    wheel1: stepResult.emitIntY,
                    wheel2: stepResult.emitIntX,
                    wheel3: 0
                ) {
                    if flagsRaw != 0 {
                        synthetic.flags = CGEventFlags(rawValue: flagsRaw)
                    }
                    synthetic.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: stepResult.dy)
                    synthetic.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: stepResult.dx)
                    synthetic.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: stepResult.dy / 10.0)
                    synthetic.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: stepResult.dx / 10.0)
                    synthetic.setIntegerValueField(.eventSourceUserData, value: Self.syntheticMarker)
                    synthetic.post(tap: .cgSessionEventTap)
                }
            }

            if shouldCancelTimer {
                animationTimer?.cancel()
                animationTimer = nil
            }
        }
    }
}
