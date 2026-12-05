import Foundation

/// A complete device snapshot, written before any change so an interrupted update can be recovered.
public struct MappingJournal: Codable, Equatable, Sendable {
    public let device: DeviceIdentity
    public let original: [KeyMapping]
    public let applied: [KeyMapping]
    public init(device: DeviceIdentity, original: [KeyMapping], applied: [KeyMapping]) {
        self.device = device
        self.original = original
        self.applied = applied
    }
}

public protocol DeviceMappingBackend {
    func read(device: DeviceIdentity) throws -> [KeyMapping]
    func write(device: DeviceIdentity, mappings: [KeyMapping]) throws
}

public protocol MappingJournalStore {
    func load() throws -> MappingJournal?
    func save(_ journal: MappingJournal) throws
    func remove() throws
}

public enum MappingReconcileOutcome: Equatable, Sendable {
    case alreadyApplied
    case applied
}

public enum MappingTransactionError: LocalizedError, Sendable {
    case alreadyActive, duplicateSource, conflictingSource, changedExternally, verificationFailed
    public var errorDescription: String? {
        switch self {
        case .alreadyActive: return "存在尚未恢复的映射记录。"
        case .duplicateSource: return "同一个来源按键存在重复定义。"
        case .conflictingSource: return "已有映射占用了相同的来源按键。"
        case .changedExternally: return "键位已被其他程序更改；DeskBridge 不会覆盖。"
        case .verificationFailed: return "设备映射读取结果与写入结果不一致。"
        }
    }
}

public struct MappingTransaction {
    private let backend: any DeviceMappingBackend
    private let journal: any MappingJournalStore

    public init(backend: any DeviceMappingBackend, journal: any MappingJournalStore) {
        self.backend = backend
        self.journal = journal
    }

    private func normalized(_ mappings: [KeyMapping]) -> [KeyMapping] {
        mappings.sorted { $0.source == $1.source ? $0.destination < $1.destination : $0.source < $1.source }
    }

    public func apply(device: DeviceIdentity, mappings: [KeyMapping]) throws {
        guard try journal.load() == nil else { throw MappingTransactionError.alreadyActive }
        guard Set(mappings.map(\.source)).count == mappings.count else { throw MappingTransactionError.duplicateSource }
        let original = try backend.read(device: device)
        guard Set(original.map(\.source)).count == original.count else { throw MappingTransactionError.duplicateSource }
        guard Set(original.map(\.source)).isDisjoint(with: mappings.map(\.source)) else { throw MappingTransactionError.conflictingSource }
        let expected = normalized(original + mappings)
        try journal.save(MappingJournal(device: device, original: normalized(original), applied: expected))
        // Do not write if another actor changed the device after the snapshot.
        guard normalized(try backend.read(device: device)) == normalized(original) else { throw MappingTransactionError.changedExternally }
        try backend.write(device: device, mappings: expected)
        guard normalized(try backend.read(device: device)) == expected else { throw MappingTransactionError.verificationFailed }
    }

    public func reconcile(
        device: DeviceIdentity,
        mappings: [KeyMapping],
        onlineIdentities: Set<DeviceIdentity>? = nil
    ) throws -> MappingReconcileOutcome {
        guard Set(mappings.map(\.source)).count == mappings.count else { throw MappingTransactionError.duplicateSource }
        let desired = normalized(mappings)
        if let saved = try journal.load() {
            if saved.device != device {
                // 若重启或 USB/2.4G 接收器重连导致同型号键盘 LocationID 漂移，且旧 LocationID 已离线，清理过期日志并迁移到新端口
                if saved.device.matchesVendorProduct(device),
                   let onlineIdentities,
                   !onlineIdentities.contains(saved.device) {
                    try journal.remove()
                    try apply(device: device, mappings: desired)
                    return .applied
                }
                throw MappingTransactionError.alreadyActive
            }
            let current = normalized(try backend.read(device: device))
            let savedOriginal = normalized(saved.original)
            let savedApplied = normalized(saved.applied)
            if current == savedApplied && normalized(savedOriginal + desired) == savedApplied {
                return .alreadyApplied
            }
            if current == savedOriginal {
                try journal.remove()
                try apply(device: device, mappings: desired)
                return .applied
            }
            if current == savedApplied {
                try restore()
                try apply(device: device, mappings: desired)
                return .applied
            }
            throw MappingTransactionError.changedExternally
        }
        try apply(device: device, mappings: desired)
        return .applied
    }

    public func restore() throws {
        guard let saved = try journal.load() else { return }
        let current = normalized(try backend.read(device: saved.device))
        if current == normalized(saved.original) { try journal.remove(); return }
        guard current == normalized(saved.applied) else { throw MappingTransactionError.changedExternally }
        try backend.write(device: saved.device, mappings: saved.original)
        guard normalized(try backend.read(device: saved.device)) == normalized(saved.original) else { throw MappingTransactionError.verificationFailed }
        try journal.remove()
    }
}

public struct FileMappingJournalStore: MappingJournalStore {
    public let url: URL
    public init(url: URL) { self.url = url }

    public func load() throws -> MappingJournal? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(MappingJournal.self, from: Data(contentsOf: url))
    }

    public func save(_ journal: MappingJournal) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(journal).write(to: url, options: .atomic)
    }

    public func remove() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
