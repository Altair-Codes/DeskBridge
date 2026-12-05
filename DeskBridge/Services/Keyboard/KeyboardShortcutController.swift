import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os

final class KeyboardShortcutController {
    private static let syntheticMarker: Int64 = 0x4442_4B53 // "DBKS"

    private struct SharedState {
        var preference: ShortcutMappingPreference
        var isExternalKeyboardOnline: Bool = false
        var isRecordingSuspended: Bool = false
        var frontmostBundleID: String?
        var remapState = ShortcutRemapState()
    }

    private let lock = OSAllocatedUnfairLock(initialState: SharedState(preference: ShortcutMappingPreference()))
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var workspaceObserver: NSObjectProtocol?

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

    @discardableResult
    func apply(preference: ShortcutMappingPreference, isExternalKeyboardOnline: Bool) -> Bool {
        lock.withLock { state in
            state.preference = preference
            state.isExternalKeyboardOnline = isExternalKeyboardOnline
            if !preference.enabled {
                state.remapState.reset()
            }
        }

        guard ShortcutMappingEngine.shouldRunTap(
            preference: preference,
            isExternalKeyboardOnline: isExternalKeyboardOnline
        ) else {
            stopEngine()
            return false
        }

        guard AXIsProcessTrusted() else {
            stopEngine()
            return false
        }

        return ensureTapRunning()
    }

    func setRecordingSuspended(_ suspended: Bool) {
        lock.withLock { state in
            state.isRecordingSuspended = suspended
            state.remapState.reset()
        }
    }

    func shutdown() {
        stopEngine()
    }

    private func ensureTapRunning() -> Bool {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
            return true
        }

        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.keyUp.rawValue)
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
            state.remapState.reset()
        }
    }

    private static let eventTapCallback: CGEventTapCallBack = { proxy, type, event, refcon in
        guard let refcon else { return Unmanaged.passUnretained(event) }
        let controller = Unmanaged<KeyboardShortcutController>.fromOpaque(refcon).takeUnretainedValue()
        return controller.handleEvent(proxy: proxy, type: type, event: event)
    }

    private func handleEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.withLock { state in
                state.remapState.reset()
            }
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown || type == .keyUp else {
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker {
            return Unmanaged.passUnretained(event)
        }

        let rawKeyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard rawKeyCode >= 0, rawKeyCode <= Int64(UInt16.max) else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(rawKeyCode)
        let modifiers = ShortcutModifier(cgFlagsRawValue: event.flags.rawValue)
        let isKeyDown = (type == .keyDown)
        let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        let decision = lock.withLock { state -> ShortcutDecision in
            let input = ShortcutKeyInput(
                keyCode: keyCode,
                modifiers: modifiers,
                isKeyDown: isKeyDown,
                isAutoRepeat: isAutoRepeat,
                frontmostBundleID: state.frontmostBundleID
            )
            return state.remapState.process(
                input: input,
                preference: state.preference,
                isExternalKeyboardOnline: state.isExternalKeyboardOnline,
                isRecordingSuspended: state.isRecordingSuspended
            )
        }

        switch decision {
        case .passthrough:
            return Unmanaged.passUnretained(event)
        case .remap(let destination):
            var flagsRaw = destination.modifiers.cgFlagsMask
            if VirtualKeyCatalog.needsSecondaryFnFlag(destination.keyCode) {
                flagsRaw |= CGEventFlags.maskSecondaryFn.rawValue
            }
            if VirtualKeyCatalog.needsNumericPadFlag(destination.keyCode) {
                flagsRaw |= CGEventFlags.maskNumericPad.rawValue
            }
            if event.flags.contains(.maskAlphaShift),
               !VirtualKeyCatalog.needsSecondaryFnFlag(destination.keyCode),
               destination.modifiers.isSubset(of: .shift) {
                flagsRaw |= CGEventFlags.maskAlphaShift.rawValue
            }

            let source = CGEventSource(stateID: .privateState)
            guard let synthetic = CGEvent(
                keyboardEventSource: source,
                virtualKey: destination.keyCode,
                keyDown: isKeyDown
            ) else {
                return Unmanaged.passUnretained(event)
            }

            synthetic.flags = CGEventFlags(rawValue: flagsRaw)
            synthetic.setIntegerValueField(.keyboardEventAutorepeat, value: isAutoRepeat ? 1 : 0)
            synthetic.setIntegerValueField(.eventSourceUserData, value: Self.syntheticMarker)
            synthetic.tapPostEvent(proxy)
            return nil
        }
    }
}
