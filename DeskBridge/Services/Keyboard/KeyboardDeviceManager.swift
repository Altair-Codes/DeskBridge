import Foundation
import IOKit.hid

final class KeyboardDeviceManager {
    private let manager: IOHIDManager
    private let onChange: @Sendable () -> Void
    private var debounceWorkItem: DispatchWorkItem?
    private var isClosed = false

    init(onChange: @escaping @Sendable () -> Void = {}) {
        self.onChange = onChange
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDDeviceUsagePageKey: 1, kIOHIDDeviceUsageKey: 6] as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOHIDDeviceCallback = { context, _, _, _ in
            guard let context else { return }
            let instance = Unmanaged<KeyboardDeviceManager>.fromOpaque(context).takeUnretainedValue()
            instance.scheduleChangeNotification()
        }
        IOHIDManagerRegisterDeviceMatchingCallback(manager, callback, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, callback, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    deinit {
        debounceWorkItem?.cancel()
        if !isClosed {
            IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            isClosed = true
        }
    }

    private func scheduleChangeNotification() {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.onChange()
        }
        debounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func devices() -> [KeyboardDevice] {
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return [] }
        return devices.map { device in
            func number(_ key: String) -> Int? { (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue }
            func string(_ key: String) -> String? { IOHIDDeviceGetProperty(device, key as CFString) as? String }
            let vendor = number(kIOHIDVendorIDKey)
            let product = number(kIOHIDProductIDKey)
            let location = number(kIOHIDLocationIDKey)
            let service = IOHIDDeviceGetService(device)
            var registryID: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &registryID)
            let builtIn = (IOHIDDeviceGetProperty(device, "Built-In" as CFString) as? NSNumber)?.boolValue
            return KeyboardDevice(
                id: String(registryID),
                name: string(kIOHIDProductKey) ?? "未命名键盘",
                vendorID: vendor,
                productID: product,
                locationID: location,
                transport: string(kIOHIDTransportKey) ?? "未知",
                builtIn: builtIn
            )
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
