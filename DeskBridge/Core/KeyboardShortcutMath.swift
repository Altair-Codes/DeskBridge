import Foundation

// MARK: - 单键 HID 映射（hidutil 层）

public struct HIDKeyOption: Equatable, Hashable, Identifiable, Sendable {
    public var id: UInt64 { usage }
    public let usage: UInt64
    public let label: String
    public let shortLabel: String
    public let category: String

    public init(usage: UInt64, label: String, shortLabel: String, category: String) {
        self.usage = usage
        self.label = label
        self.shortLabel = shortLabel
        self.category = category
    }
}

public enum HIDKeyCatalog {
    public static let options: [HIDKeyOption] = [
        // 修饰键
        HIDKeyOption(usage: 0xE0, label: "左 Control ⌃", shortLabel: "左 Ctrl ⌃", category: "修饰键"),
        HIDKeyOption(usage: 0xE1, label: "左 Shift ⇧", shortLabel: "左 Shift ⇧", category: "修饰键"),
        HIDKeyOption(usage: 0xE2, label: "左 Alt / Option ⌥", shortLabel: "左 Alt / ⌥", category: "修饰键"),
        HIDKeyOption(usage: 0xE3, label: "左 Win / Command ⌘", shortLabel: "左 Win / ⌘", category: "修饰键"),
        HIDKeyOption(usage: 0xE4, label: "右 Control ⌃", shortLabel: "右 Ctrl ⌃", category: "修饰键"),
        HIDKeyOption(usage: 0xE5, label: "右 Shift ⇧", shortLabel: "右 Shift ⇧", category: "修饰键"),
        HIDKeyOption(usage: 0xE6, label: "右 Alt / Option ⌥", shortLabel: "右 Alt / ⌥", category: "修饰键"),
        HIDKeyOption(usage: 0xE7, label: "右 Win / Command ⌘", shortLabel: "右 Win / ⌘", category: "修饰键"),
        HIDKeyOption(usage: 0x39, label: "Caps Lock ⇪", shortLabel: "Caps ⇪", category: "修饰键"),

        // 控制与编辑
        HIDKeyOption(usage: 0x29, label: "Escape ⎋", shortLabel: "Esc ⎋", category: "控制与编辑"),
        HIDKeyOption(usage: 0x2B, label: "Tab ⇥", shortLabel: "Tab ⇥", category: "控制与编辑"),
        HIDKeyOption(usage: 0x2A, label: "Backspace ⌫", shortLabel: "⌫", category: "控制与编辑"),
        HIDKeyOption(usage: 0x4C, label: "Forward Delete ⌦", shortLabel: "Del ⌦", category: "控制与编辑"),
        HIDKeyOption(usage: 0x28, label: "Return ↩", shortLabel: "Return ↩", category: "控制与编辑"),
        HIDKeyOption(usage: 0x2C, label: "Space ␣", shortLabel: "Space", category: "控制与编辑"),
        HIDKeyOption(usage: 0x49, label: "Insert", shortLabel: "Insert", category: "控制与编辑"),
        HIDKeyOption(usage: 0x65, label: "Menu / Application", shortLabel: "Menu", category: "控制与编辑"),

        // 导航
        HIDKeyOption(usage: 0x4A, label: "Home ↖", shortLabel: "Home", category: "导航"),
        HIDKeyOption(usage: 0x4D, label: "End ↘", shortLabel: "End", category: "导航"),
        HIDKeyOption(usage: 0x4B, label: "Page Up ⇞", shortLabel: "PgUp", category: "导航"),
        HIDKeyOption(usage: 0x4E, label: "Page Down ⇟", shortLabel: "PgDn", category: "导航"),
        HIDKeyOption(usage: 0x52, label: "上箭头 ↑", shortLabel: "↑", category: "导航"),
        HIDKeyOption(usage: 0x51, label: "下箭头 ↓", shortLabel: "↓", category: "导航"),
        HIDKeyOption(usage: 0x50, label: "左箭头 ←", shortLabel: "←", category: "导航"),
        HIDKeyOption(usage: 0x4F, label: "右箭头 →", shortLabel: "→", category: "导航"),

        // 功能键 F1–F12
        HIDKeyOption(usage: 0x3A, label: "F1", shortLabel: "F1", category: "功能键"),
        HIDKeyOption(usage: 0x3B, label: "F2", shortLabel: "F2", category: "功能键"),
        HIDKeyOption(usage: 0x3C, label: "F3", shortLabel: "F3", category: "功能键"),
        HIDKeyOption(usage: 0x3D, label: "F4", shortLabel: "F4", category: "功能键"),
        HIDKeyOption(usage: 0x3E, label: "F5", shortLabel: "F5", category: "功能键"),
        HIDKeyOption(usage: 0x3F, label: "F6", shortLabel: "F6", category: "功能键"),
        HIDKeyOption(usage: 0x40, label: "F7", shortLabel: "F7", category: "功能键"),
        HIDKeyOption(usage: 0x41, label: "F8", shortLabel: "F8", category: "功能键"),
        HIDKeyOption(usage: 0x42, label: "F9", shortLabel: "F9", category: "功能键"),
        HIDKeyOption(usage: 0x43, label: "F10", shortLabel: "F10", category: "功能键"),
        HIDKeyOption(usage: 0x44, label: "F11", shortLabel: "F11", category: "功能键"),
        HIDKeyOption(usage: 0x45, label: "F12", shortLabel: "F12", category: "功能键"),

        // 字母 A–Z (0x04..0x1D)
        HIDKeyOption(usage: 0x04, label: "A", shortLabel: "A", category: "字母"),
        HIDKeyOption(usage: 0x05, label: "B", shortLabel: "B", category: "字母"),
        HIDKeyOption(usage: 0x06, label: "C", shortLabel: "C", category: "字母"),
        HIDKeyOption(usage: 0x07, label: "D", shortLabel: "D", category: "字母"),
        HIDKeyOption(usage: 0x08, label: "E", shortLabel: "E", category: "字母"),
        HIDKeyOption(usage: 0x09, label: "F", shortLabel: "F", category: "字母"),
        HIDKeyOption(usage: 0x0A, label: "G", shortLabel: "G", category: "字母"),
        HIDKeyOption(usage: 0x0B, label: "H", shortLabel: "H", category: "字母"),
        HIDKeyOption(usage: 0x0C, label: "I", shortLabel: "I", category: "字母"),
        HIDKeyOption(usage: 0x0D, label: "J", shortLabel: "J", category: "字母"),
        HIDKeyOption(usage: 0x0E, label: "K", shortLabel: "K", category: "字母"),
        HIDKeyOption(usage: 0x0F, label: "L", shortLabel: "L", category: "字母"),
        HIDKeyOption(usage: 0x10, label: "M", shortLabel: "M", category: "字母"),
        HIDKeyOption(usage: 0x11, label: "N", shortLabel: "N", category: "字母"),
        HIDKeyOption(usage: 0x12, label: "O", shortLabel: "O", category: "字母"),
        HIDKeyOption(usage: 0x13, label: "P", shortLabel: "P", category: "字母"),
        HIDKeyOption(usage: 0x14, label: "Q", shortLabel: "Q", category: "字母"),
        HIDKeyOption(usage: 0x15, label: "R", shortLabel: "R", category: "字母"),
        HIDKeyOption(usage: 0x16, label: "S", shortLabel: "S", category: "字母"),
        HIDKeyOption(usage: 0x17, label: "T", shortLabel: "T", category: "字母"),
        HIDKeyOption(usage: 0x18, label: "U", shortLabel: "U", category: "字母"),
        HIDKeyOption(usage: 0x19, label: "V", shortLabel: "V", category: "字母"),
        HIDKeyOption(usage: 0x1A, label: "W", shortLabel: "W", category: "字母"),
        HIDKeyOption(usage: 0x1B, label: "X", shortLabel: "X", category: "字母"),
        HIDKeyOption(usage: 0x1C, label: "Y", shortLabel: "Y", category: "字母"),
        HIDKeyOption(usage: 0x1D, label: "Z", shortLabel: "Z", category: "字母"),

        // 数字 1–0 (0x1E..0x27)
        HIDKeyOption(usage: 0x1E, label: "1", shortLabel: "1", category: "数字"),
        HIDKeyOption(usage: 0x1F, label: "2", shortLabel: "2", category: "数字"),
        HIDKeyOption(usage: 0x20, label: "3", shortLabel: "3", category: "数字"),
        HIDKeyOption(usage: 0x21, label: "4", shortLabel: "4", category: "数字"),
        HIDKeyOption(usage: 0x22, label: "5", shortLabel: "5", category: "数字"),
        HIDKeyOption(usage: 0x23, label: "6", shortLabel: "6", category: "数字"),
        HIDKeyOption(usage: 0x24, label: "7", shortLabel: "7", category: "数字"),
        HIDKeyOption(usage: 0x25, label: "8", shortLabel: "8", category: "数字"),
        HIDKeyOption(usage: 0x26, label: "9", shortLabel: "9", category: "数字"),
        HIDKeyOption(usage: 0x27, label: "0", shortLabel: "0", category: "数字"),

        // 符号
        HIDKeyOption(usage: 0x35, label: "` / ~", shortLabel: "`", category: "符号"),
        HIDKeyOption(usage: 0x2D, label: "- / _", shortLabel: "-", category: "符号"),
        HIDKeyOption(usage: 0x2E, label: "= / +", shortLabel: "=", category: "符号"),
        HIDKeyOption(usage: 0x2F, label: "[ / {", shortLabel: "[", category: "符号"),
        HIDKeyOption(usage: 0x30, label: "] / }", shortLabel: "]", category: "符号"),
        HIDKeyOption(usage: 0x31, label: "\\ / |", shortLabel: "\\", category: "符号")
    ]

    private static let byUsage: [UInt64: HIDKeyOption] = {
        Dictionary(uniqueKeysWithValues: options.map { ($0.usage, $0) })
    }()

    public static func label(for usage: UInt64) -> String {
        byUsage[usage]?.label ?? String(format: "HID 0x%02X", usage)
    }

    public static func shortLabel(for usage: UInt64) -> String {
        byUsage[usage]?.shortLabel ?? String(format: "0x%02X", usage)
    }
}

public struct SingleKeyRule: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var sourceUsage: UInt64
    public var destinationUsage: UInt64
    public var enabled: Bool

    public init(id: UUID = UUID(), sourceUsage: UInt64, destinationUsage: UInt64, enabled: Bool = true) {
        self.id = id
        self.sourceUsage = sourceUsage
        self.destinationUsage = destinationUsage
        self.enabled = enabled
    }

    public static let defaultMacLayout: [SingleKeyRule] = [
        SingleKeyRule(
            id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
            sourceUsage: 0xE2,
            destinationUsage: 0xE3,
            enabled: true
        ),
        SingleKeyRule(
            id: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!,
            sourceUsage: 0xE3,
            destinationUsage: 0xE2,
            enabled: true
        ),
        SingleKeyRule(
            id: UUID(uuidString: "00000000-0000-4000-8000-000000000003")!,
            sourceUsage: 0xE6,
            destinationUsage: 0xE7,
            enabled: true
        ),
        SingleKeyRule(
            id: UUID(uuidString: "00000000-0000-4000-8000-000000000004")!,
            sourceUsage: 0xE7,
            destinationUsage: 0xE6,
            enabled: true
        )
    ]
}

public enum SingleKeyPreset: String, CaseIterable, Identifiable, Sendable {
    case macLayout
    case capsLockToEscape
    case capsLockToControl
    case swapCapsAndLeftControl
    case menuKeyToRightCommand
    case insertToForwardDelete

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .macLayout: return "恢复默认 Mac 布局（Alt ↔ Win）"
        case .capsLockToEscape: return "Caps Lock → Esc"
        case .capsLockToControl: return "Caps Lock → 左 Control ⌃"
        case .swapCapsAndLeftControl: return "Caps Lock ↔ 左 Control"
        case .menuKeyToRightCommand: return "Menu → 右 Command ⌘"
        case .insertToForwardDelete: return "Insert → Forward Delete ⌦"
        }
    }

    public var rules: [SingleKeyRule] {
        switch self {
        case .macLayout:
            return SingleKeyRule.defaultMacLayout
        case .capsLockToEscape:
            return [SingleKeyRule(sourceUsage: 0x39, destinationUsage: 0x29)]
        case .capsLockToControl:
            return [SingleKeyRule(sourceUsage: 0x39, destinationUsage: 0xE0)]
        case .swapCapsAndLeftControl:
            return [
                SingleKeyRule(sourceUsage: 0x39, destinationUsage: 0xE0),
                SingleKeyRule(sourceUsage: 0xE0, destinationUsage: 0x39)
            ]
        case .menuKeyToRightCommand:
            return [SingleKeyRule(sourceUsage: 0x65, destinationUsage: 0xE7)]
        case .insertToForwardDelete:
            return [SingleKeyRule(sourceUsage: 0x49, destinationUsage: 0x4C)]
        }
    }
}

public enum SingleKeyValidationResult: Equatable, Sendable {
    case valid([KeyMapping])
    case empty
    case duplicateSource(UInt64)
    case selfMapping(UInt64)

    public var errorMessage: String? {
        switch self {
        case .valid:
            return nil
        case .empty:
            return "当前没有启用的单键映射规则。"
        case .duplicateSource(let usage):
            return "存在重复的来源按键「\(HIDKeyCatalog.label(for: usage))」，请关闭或删除重复项。"
        case .selfMapping(let usage):
            return "「\(HIDKeyCatalog.label(for: usage))」的来源与目标不能相同。"
        }
    }
}

public enum SingleKeyMappingEngine {
    public static func resolve(rules: [SingleKeyRule]) -> SingleKeyValidationResult {
        let active = rules.filter(\.enabled)
        guard !active.isEmpty else { return .empty }

        var seenSources = Set<UInt64>()
        var mappings: [KeyMapping] = []
        mappings.reserveCapacity(active.count)

        for rule in active {
            if rule.sourceUsage == rule.destinationUsage {
                return .selfMapping(rule.sourceUsage)
            }
            if !seenSources.insert(rule.sourceUsage).inserted {
                return .duplicateSource(rule.sourceUsage)
            }
            mappings.append(KeyMapping(source: rule.sourceUsage, destination: rule.destinationUsage))
        }

        return .valid(normalize(mappings))
    }

    public static func isMatchingApplied(rules: [SingleKeyRule], applied: [KeyMapping]) -> Bool {
        guard case .valid(let expected) = resolve(rules: rules) else {
            return false
        }
        return normalize(expected) == normalize(applied)
    }

    public static func mergePreset(
        _ presetRules: [SingleKeyRule],
        into existing: [SingleKeyRule]
    ) -> (merged: [SingleKeyRule], addedCount: Int, skippedCount: Int) {
        var result = existing
        var existingSources = Set(existing.map(\.sourceUsage))
        var added = 0
        var skipped = 0

        for rule in presetRules {
            if existingSources.insert(rule.sourceUsage).inserted {
                result.append(
                    SingleKeyRule(
                        sourceUsage: rule.sourceUsage,
                        destinationUsage: rule.destinationUsage,
                        enabled: rule.enabled
                    )
                )
                added += 1
            } else {
                skipped += 1
            }
        }
        return (result, added, skipped)
    }

    private static func normalize(_ mappings: [KeyMapping]) -> [KeyMapping] {
        mappings.sorted { $0.source == $1.source ? $0.destination < $1.destination : $0.source < $1.source }
    }
}

// MARK: - 组合快捷键映射（CGEventTap 层）

public struct ShortcutModifier: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let command = ShortcutModifier(rawValue: 1 << 0)
    public static let option = ShortcutModifier(rawValue: 1 << 1)
    public static let control = ShortcutModifier(rawValue: 1 << 2)
    public static let shift = ShortcutModifier(rawValue: 1 << 3)

    // CoreGraphics CGEventFlags 语义修饰键位掩码（忽略 CapsLock / SecondaryFn / NumericPad / 左右设备低 16 位）
    private static let cgMaskShift: UInt64 = 0x0002_0000
    private static let cgMaskControl: UInt64 = 0x0004_0000
    private static let cgMaskAlternate: UInt64 = 0x0008_0000
    private static let cgMaskCommand: UInt64 = 0x0010_0000

    public init(cgFlagsRawValue: UInt64) {
        var mods: ShortcutModifier = []
        if (cgFlagsRawValue & Self.cgMaskCommand) != 0 { mods.insert(.command) }
        if (cgFlagsRawValue & Self.cgMaskAlternate) != 0 { mods.insert(.option) }
        if (cgFlagsRawValue & Self.cgMaskControl) != 0 { mods.insert(.control) }
        if (cgFlagsRawValue & Self.cgMaskShift) != 0 { mods.insert(.shift) }
        self = mods
    }

    public var cgFlagsMask: UInt64 {
        var raw: UInt64 = 0
        if contains(.control) { raw |= Self.cgMaskControl }
        if contains(.option) { raw |= Self.cgMaskAlternate }
        if contains(.shift) { raw |= Self.cgMaskShift }
        if contains(.command) { raw |= Self.cgMaskCommand }
        return raw
    }

    public var displaySymbols: String {
        var result = ""
        if contains(.control) { result += "⌃" }
        if contains(.option) { result += "⌥" }
        if contains(.shift) { result += "⇧" }
        if contains(.command) { result += "⌘" }
        return result
    }
}

public struct VirtualKeyOption: Equatable, Hashable, Identifiable, Sendable {
    public var id: UInt16 { keyCode }
    public let keyCode: UInt16
    public let label: String
    public let category: String

    public init(keyCode: UInt16, label: String, category: String) {
        self.keyCode = keyCode
        self.label = label
        self.category = category
    }
}

public enum VirtualKeyCatalog {
    public static let options: [VirtualKeyOption] = [
        // 字母 A–Z（依据 HIToolbox/Events.h kVK_ANSI_*）
        VirtualKeyOption(keyCode: 0x00, label: "A", category: "字母"),
        VirtualKeyOption(keyCode: 0x0B, label: "B", category: "字母"),
        VirtualKeyOption(keyCode: 0x08, label: "C", category: "字母"),
        VirtualKeyOption(keyCode: 0x02, label: "D", category: "字母"),
        VirtualKeyOption(keyCode: 0x0E, label: "E", category: "字母"),
        VirtualKeyOption(keyCode: 0x03, label: "F", category: "字母"),
        VirtualKeyOption(keyCode: 0x05, label: "G", category: "字母"),
        VirtualKeyOption(keyCode: 0x04, label: "H", category: "字母"),
        VirtualKeyOption(keyCode: 0x22, label: "I", category: "字母"),
        VirtualKeyOption(keyCode: 0x26, label: "J", category: "字母"),
        VirtualKeyOption(keyCode: 0x28, label: "K", category: "字母"),
        VirtualKeyOption(keyCode: 0x25, label: "L", category: "字母"),
        VirtualKeyOption(keyCode: 0x2E, label: "M", category: "字母"),
        VirtualKeyOption(keyCode: 0x2D, label: "N", category: "字母"),
        VirtualKeyOption(keyCode: 0x1F, label: "O", category: "字母"),
        VirtualKeyOption(keyCode: 0x23, label: "P", category: "字母"),
        VirtualKeyOption(keyCode: 0x0C, label: "Q", category: "字母"),
        VirtualKeyOption(keyCode: 0x0F, label: "R", category: "字母"),
        VirtualKeyOption(keyCode: 0x01, label: "S", category: "字母"),
        VirtualKeyOption(keyCode: 0x11, label: "T", category: "字母"),
        VirtualKeyOption(keyCode: 0x20, label: "U", category: "字母"),
        VirtualKeyOption(keyCode: 0x09, label: "V", category: "字母"),
        VirtualKeyOption(keyCode: 0x0D, label: "W", category: "字母"),
        VirtualKeyOption(keyCode: 0x07, label: "X", category: "字母"),
        VirtualKeyOption(keyCode: 0x10, label: "Y", category: "字母"),
        VirtualKeyOption(keyCode: 0x06, label: "Z", category: "字母"),

        // 数字 0–9
        VirtualKeyOption(keyCode: 0x12, label: "1", category: "数字"),
        VirtualKeyOption(keyCode: 0x13, label: "2", category: "数字"),
        VirtualKeyOption(keyCode: 0x14, label: "3", category: "数字"),
        VirtualKeyOption(keyCode: 0x15, label: "4", category: "数字"),
        VirtualKeyOption(keyCode: 0x17, label: "5", category: "数字"),
        VirtualKeyOption(keyCode: 0x16, label: "6", category: "数字"),
        VirtualKeyOption(keyCode: 0x1A, label: "7", category: "数字"),
        VirtualKeyOption(keyCode: 0x1C, label: "8", category: "数字"),
        VirtualKeyOption(keyCode: 0x19, label: "9", category: "数字"),
        VirtualKeyOption(keyCode: 0x1D, label: "0", category: "数字"),

        // 导航与编辑
        VirtualKeyOption(keyCode: 0x7B, label: "←", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x7C, label: "→", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x7D, label: "↓", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x7E, label: "↑", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x73, label: "Home", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x77, label: "End", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x74, label: "PageUp", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x79, label: "PageDown", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x35, label: "⎋ Esc", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x24, label: "↩ Return", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x30, label: "⇥ Tab", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x31, label: "␣ Space", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x33, label: "⌫ Backspace", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x75, label: "⌦ ForwardDel", category: "导航与编辑"),
        VirtualKeyOption(keyCode: 0x72, label: "Insert / Help", category: "导航与编辑"),

        // 功能键 F1–F12
        VirtualKeyOption(keyCode: 0x7A, label: "F1", category: "功能键"),
        VirtualKeyOption(keyCode: 0x78, label: "F2", category: "功能键"),
        VirtualKeyOption(keyCode: 0x63, label: "F3", category: "功能键"),
        VirtualKeyOption(keyCode: 0x76, label: "F4", category: "功能键"),
        VirtualKeyOption(keyCode: 0x60, label: "F5", category: "功能键"),
        VirtualKeyOption(keyCode: 0x61, label: "F6", category: "功能键"),
        VirtualKeyOption(keyCode: 0x62, label: "F7", category: "功能键"),
        VirtualKeyOption(keyCode: 0x64, label: "F8", category: "功能键"),
        VirtualKeyOption(keyCode: 0x65, label: "F9", category: "功能键"),
        VirtualKeyOption(keyCode: 0x6D, label: "F10", category: "功能键"),
        VirtualKeyOption(keyCode: 0x67, label: "F11", category: "功能键"),
        VirtualKeyOption(keyCode: 0x6F, label: "F12", category: "功能键"),

        // 标点符号
        VirtualKeyOption(keyCode: 0x32, label: "`", category: "标点"),
        VirtualKeyOption(keyCode: 0x1B, label: "-", category: "标点"),
        VirtualKeyOption(keyCode: 0x18, label: "=", category: "标点"),
        VirtualKeyOption(keyCode: 0x21, label: "[", category: "标点"),
        VirtualKeyOption(keyCode: 0x1E, label: "]", category: "标点"),
        VirtualKeyOption(keyCode: 0x2A, label: "\\", category: "标点"),
        VirtualKeyOption(keyCode: 0x29, label: ";", category: "标点"),
        VirtualKeyOption(keyCode: 0x27, label: "'", category: "标点"),
        VirtualKeyOption(keyCode: 0x2B, label: ",", category: "标点"),
        VirtualKeyOption(keyCode: 0x2F, label: ".", category: "标点"),
        VirtualKeyOption(keyCode: 0x2C, label: "/", category: "标点")
    ]

    private static let byKeyCode: [UInt16: VirtualKeyOption] = {
        Dictionary(uniqueKeysWithValues: options.map { ($0.keyCode, $0) })
    }()

    private static let extraLabels: [UInt16: String] = [
        0x69: "F13", 0x6B: "F14", 0x71: "F15", 0x6A: "F16",
        0x40: "F17", 0x4F: "F18", 0x50: "F19", 0x5A: "F20",
        0x4C: "Keypad Enter", 0x47: "Keypad Clear",
        0x52: "Keypad 0", 0x53: "Keypad 1", 0x54: "Keypad 2", 0x55: "Keypad 3",
        0x56: "Keypad 4", 0x57: "Keypad 5", 0x58: "Keypad 6", 0x59: "Keypad 7",
        0x5B: "Keypad 8", 0x5C: "Keypad 9"
    ]

    private static let functionAndNavigationKeyCodes: Set<UInt16> = [
        0x72, 0x73, 0x74, 0x75, 0x77, 0x79, // Help/Insert, Home, PageUp, ForwardDelete, End, PageDown
        0x7B, 0x7C, 0x7D, 0x7E,             // Arrows
        0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F, // F1..F12
        0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A // F13..F20
    ]

    public static func isModifierKeyCode(_ keyCode: UInt16) -> Bool {
        (0x36...0x3F).contains(keyCode)
    }

    public static func isStandaloneTriggerAllowed(_ keyCode: UInt16) -> Bool {
        let standaloneNavigation: Set<UInt16> = [0x72, 0x73, 0x74, 0x75, 0x77, 0x79]
        let functionKeys: Set<UInt16> = [
            0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
            0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A
        ]
        return standaloneNavigation.contains(keyCode) || functionKeys.contains(keyCode)
    }

    public static func needsSecondaryFnFlag(_ keyCode: UInt16) -> Bool {
        functionAndNavigationKeyCodes.contains(keyCode)
    }

    public static func needsNumericPadFlag(_ keyCode: UInt16) -> Bool {
        (0x7B...0x7E).contains(keyCode)
    }

    public static func displayLabel(for keyCode: UInt16) -> String {
        if let option = byKeyCode[keyCode] {
            return option.label
        }
        if let extra = extraLabels[keyCode] {
            return extra
        }
        return String(format: "Key(0x%02X)", keyCode)
    }
}

public struct KeyCombo: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt16
    public var modifiers: ShortcutModifier

    public init(keyCode: UInt16, modifiers: ShortcutModifier = []) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var isValidSource: Bool {
        !VirtualKeyCatalog.isModifierKeyCode(keyCode)
            && (!modifiers.isEmpty || VirtualKeyCatalog.isStandaloneTriggerAllowed(keyCode))
    }

    public var isValidDestination: Bool {
        !VirtualKeyCatalog.isModifierKeyCode(keyCode)
    }

    public var displayText: String {
        modifiers.displaySymbols + VirtualKeyCatalog.displayLabel(for: keyCode)
    }
}

public struct ShortcutRule: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var source: KeyCombo
    public var destination: KeyCombo
    public var enabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        source: KeyCombo,
        destination: KeyCombo,
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.source = source
        self.destination = destination
        self.enabled = enabled
    }
}

public enum ShortcutActivationScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case always
    case onlyWhenExternalKeyboardConnected

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .always:
            return "始终全局生效"
        case .onlyWhenExternalKeyboardConnected:
            return "仅所选外接键盘在线时生效"
        }
    }
}

public struct ShortcutMappingPreference: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var scope: ShortcutActivationScope
    public var rules: [ShortcutRule]
    public var excludedBundleIDs: [String]

    public init(
        enabled: Bool = false,
        scope: ShortcutActivationScope = .always,
        rules: [ShortcutRule] = [],
        excludedBundleIDs: [String] = []
    ) {
        self.enabled = enabled
        self.scope = scope
        self.rules = rules
        self.excludedBundleIDs = excludedBundleIDs
    }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case scope
        case rules
        case excludedBundleIDs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        scope = try container.decodeIfPresent(ShortcutActivationScope.self, forKey: .scope) ?? .always
        rules = try container.decodeIfPresent([ShortcutRule].self, forKey: .rules) ?? []
        excludedBundleIDs = try container.decodeIfPresent([String].self, forKey: .excludedBundleIDs) ?? []
    }
}

public enum ShortcutPresetPack: String, CaseIterable, Identifiable, Sendable {
    case windowsEditing
    case windowsNavigation
    case vimArrows
    case windowAndEsc

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .windowsEditing: return "Windows 常用编辑 (Ctrl→⌘)"
        case .windowsNavigation: return "行首行尾与词跳转 (Home/End)"
        case .vimArrows: return "Vim 方向键 (⌥+HJKL)"
        case .windowAndEsc: return "实用增强 (⌥F4 / ⌃[)"
        }
    }

    public var shortTitle: String {
        switch self {
        case .windowsEditing: return "Windows 编辑 Ctrl→⌘"
        case .windowsNavigation: return "行首行尾 Home/End"
        case .vimArrows: return "Vim ⌥+HJKL"
        case .windowAndEsc: return "实用 ⌥F4 / ⌃["
        }
    }

    public var rules: [ShortcutRule] {
        switch self {
        case .windowsEditing:
            return [
                ShortcutRule(name: "复制", source: KeyCombo(keyCode: 0x08, modifiers: .control), destination: KeyCombo(keyCode: 0x08, modifiers: .command)),
                ShortcutRule(name: "粘贴", source: KeyCombo(keyCode: 0x09, modifiers: .control), destination: KeyCombo(keyCode: 0x09, modifiers: .command)),
                ShortcutRule(name: "剪切", source: KeyCombo(keyCode: 0x07, modifiers: .control), destination: KeyCombo(keyCode: 0x07, modifiers: .command)),
                ShortcutRule(name: "撤销", source: KeyCombo(keyCode: 0x06, modifiers: .control), destination: KeyCombo(keyCode: 0x06, modifiers: .command)),
                ShortcutRule(name: "重做", source: KeyCombo(keyCode: 0x10, modifiers: .control), destination: KeyCombo(keyCode: 0x06, modifiers: [.command, .shift])),
                ShortcutRule(name: "全选", source: KeyCombo(keyCode: 0x00, modifiers: .control), destination: KeyCombo(keyCode: 0x00, modifiers: .command)),
                ShortcutRule(name: "保存", source: KeyCombo(keyCode: 0x01, modifiers: .control), destination: KeyCombo(keyCode: 0x01, modifiers: .command)),
                ShortcutRule(name: "查找", source: KeyCombo(keyCode: 0x03, modifiers: .control), destination: KeyCombo(keyCode: 0x03, modifiers: .command)),
                ShortcutRule(name: "关闭标签页", source: KeyCombo(keyCode: 0x0D, modifiers: .control), destination: KeyCombo(keyCode: 0x0D, modifiers: .command)),
                ShortcutRule(name: "新建标签页", source: KeyCombo(keyCode: 0x11, modifiers: .control), destination: KeyCombo(keyCode: 0x11, modifiers: .command))
            ]
        case .windowsNavigation:
            return [
                ShortcutRule(name: "跳至行首", source: KeyCombo(keyCode: 0x73), destination: KeyCombo(keyCode: 0x7B, modifiers: .command)),
                ShortcutRule(name: "跳至行尾", source: KeyCombo(keyCode: 0x77), destination: KeyCombo(keyCode: 0x7C, modifiers: .command)),
                ShortcutRule(name: "选区至行首", source: KeyCombo(keyCode: 0x73, modifiers: .shift), destination: KeyCombo(keyCode: 0x7B, modifiers: [.command, .shift])),
                ShortcutRule(name: "选区至行尾", source: KeyCombo(keyCode: 0x77, modifiers: .shift), destination: KeyCombo(keyCode: 0x7C, modifiers: [.command, .shift])),
                ShortcutRule(name: "左跳一词", source: KeyCombo(keyCode: 0x7B, modifiers: .control), destination: KeyCombo(keyCode: 0x7B, modifiers: .option)),
                ShortcutRule(name: "右跳一词", source: KeyCombo(keyCode: 0x7C, modifiers: .control), destination: KeyCombo(keyCode: 0x7C, modifiers: .option)),
                ShortcutRule(name: "向左选一词", source: KeyCombo(keyCode: 0x7B, modifiers: [.control, .shift]), destination: KeyCombo(keyCode: 0x7B, modifiers: [.option, .shift])),
                ShortcutRule(name: "向右选一词", source: KeyCombo(keyCode: 0x7C, modifiers: [.control, .shift]), destination: KeyCombo(keyCode: 0x7C, modifiers: [.option, .shift])),
                ShortcutRule(name: "向左删一词", source: KeyCombo(keyCode: 0x33, modifiers: .control), destination: KeyCombo(keyCode: 0x33, modifiers: .option))
            ]
        case .vimArrows:
            return [
                ShortcutRule(name: "左移", source: KeyCombo(keyCode: 0x04, modifiers: .option), destination: KeyCombo(keyCode: 0x7B)),
                ShortcutRule(name: "下移", source: KeyCombo(keyCode: 0x26, modifiers: .option), destination: KeyCombo(keyCode: 0x7D)),
                ShortcutRule(name: "上移", source: KeyCombo(keyCode: 0x28, modifiers: .option), destination: KeyCombo(keyCode: 0x7E)),
                ShortcutRule(name: "右移", source: KeyCombo(keyCode: 0x25, modifiers: .option), destination: KeyCombo(keyCode: 0x7C))
            ]
        case .windowAndEsc:
            return [
                ShortcutRule(name: "关闭当前应用", source: KeyCombo(keyCode: 0x76, modifiers: .option), destination: KeyCombo(keyCode: 0x0C, modifiers: .command)),
                ShortcutRule(name: "快速 Esc", source: KeyCombo(keyCode: 0x21, modifiers: .control), destination: KeyCombo(keyCode: 0x35))
            ]
        }
    }
}

public struct ShortcutKeyInput: Equatable, Sendable {
    public let keyCode: UInt16
    public let modifiers: ShortcutModifier
    public let isKeyDown: Bool
    public let isAutoRepeat: Bool
    public let frontmostBundleID: String?

    public init(
        keyCode: UInt16,
        modifiers: ShortcutModifier,
        isKeyDown: Bool,
        isAutoRepeat: Bool = false,
        frontmostBundleID: String?
    ) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.isKeyDown = isKeyDown
        self.isAutoRepeat = isAutoRepeat
        self.frontmostBundleID = frontmostBundleID
    }
}

public enum ShortcutDecision: Equatable, Sendable {
    case passthrough
    case remap(destination: KeyCombo)
}

public struct ShortcutRemapState: Equatable, Sendable {
    private var activeRemaps: [UInt16: KeyCombo] = [:]

    public init() {}

    public var activeRemapCount: Int { activeRemaps.count }

    public mutating func reset() {
        activeRemaps.removeAll(keepingCapacity: false)
    }

    public mutating func process(
        input: ShortcutKeyInput,
        preference: ShortcutMappingPreference,
        isExternalKeyboardOnline: Bool,
        isRecordingSuspended: Bool
    ) -> ShortcutDecision {
        // keyUp 优先与已按下重映射配对，避免用户提前松开修饰键或切换焦点时产生卡键。
        if !input.isKeyDown {
            if let activeDestination = activeRemaps.removeValue(forKey: input.keyCode) {
                return .remap(destination: activeDestination)
            }
            return .passthrough
        }

        guard !isRecordingSuspended, preference.enabled else {
            return .passthrough
        }

        if preference.scope == .onlyWhenExternalKeyboardConnected && !isExternalKeyboardOnline {
            return .passthrough
        }

        if let bundleID = input.frontmostBundleID, !bundleID.isEmpty {
            let lowered = bundleID.lowercased()
            if preference.excludedBundleIDs.contains(where: {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowered
            }) {
                return .passthrough
            }
        }

        let incoming = KeyCombo(keyCode: input.keyCode, modifiers: input.modifiers)
        guard let matched = preference.rules.first(where: { rule in
            rule.enabled
                && rule.source == incoming
                && rule.source.isValidSource
                && rule.destination.isValidDestination
                && rule.source != rule.destination
        }) else {
            return .passthrough
        }

        activeRemaps[input.keyCode] = matched.destination
        return .remap(destination: matched.destination)
    }
}

public enum ShortcutMappingEngine {
    public static func shouldRunTap(
        preference: ShortcutMappingPreference,
        isExternalKeyboardOnline: Bool
    ) -> Bool {
        guard preference.enabled else { return false }
        let hasActiveRule = preference.rules.contains {
            $0.enabled && $0.source.isValidSource && $0.destination.isValidDestination && $0.source != $0.destination
        }
        guard hasActiveRule else { return false }
        if preference.scope == .onlyWhenExternalKeyboardConnected && !isExternalKeyboardOnline {
            return false
        }
        return true
    }

    public static func validateCandidate(
        source: KeyCombo,
        destination: KeyCombo,
        existingRules: [ShortcutRule],
        ignoringRuleID: UUID? = nil
    ) -> String? {
        if VirtualKeyCatalog.isModifierKeyCode(source.keyCode) {
            return "来源主键不能是纯修饰键；纯修饰键对调请使用上方「单键映射」。"
        }
        if VirtualKeyCatalog.isModifierKeyCode(destination.keyCode) {
            return "目标主键不能是纯修饰键；请指定带有非修饰主键的组合或单键。"
        }
        if !source.isValidSource {
            return "来源触发必须包含修饰键（⌃ ⌥ ⇧ ⌘），或是 Home / End / PageUp / PageDown / Delete ⌦ / F1–F20。"
        }
        if source == destination {
            return "来源与目标组合键完全相同，无需映射。"
        }
        if existingRules.contains(where: { $0.id != ignoringRuleID && $0.source == source }) {
            return "已存在来源同为「\(source.displayText)」的映射规则。"
        }
        return nil
    }

    public static func mergePresets(
        _ presets: [ShortcutRule],
        into existing: [ShortcutRule]
    ) -> (merged: [ShortcutRule], addedCount: Int, skippedCount: Int) {
        var result = existing
        var existingSources = Set(existing.map(\.source))
        var added = 0
        var skipped = 0

        for rule in presets {
            guard rule.source.isValidSource, rule.destination.isValidDestination, rule.source != rule.destination else {
                skipped += 1
                continue
            }
            if existingSources.insert(rule.source).inserted {
                result.append(
                    ShortcutRule(
                        name: rule.name,
                        source: rule.source,
                        destination: rule.destination,
                        enabled: true
                    )
                )
                added += 1
            } else {
                skipped += 1
            }
        }

        return (result, added, skipped)
    }
}
