import Foundation

enum LegacyMigration {
    /// 首次启动 DeskBridge 时，从旧 Winlay 目录无损复制配置与恢复记录（保留原目录不动）。
    static func migrateWinlayDataIfNeeded(fileManager: FileManager = .default) {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let oldDir = appSupport.appendingPathComponent("Winlay", isDirectory: true)
        let newDir = appSupport.appendingPathComponent("DeskBridge", isDirectory: true)

        let newConfig = newDir.appendingPathComponent("configuration.json")
        guard !fileManager.fileExists(atPath: newConfig.path),
              fileManager.fileExists(atPath: oldDir.path) else {
            return
        }

        do {
            try fileManager.createDirectory(at: newDir, withIntermediateDirectories: true)
            for filename in ["configuration.json", "mapping-journal.json"] {
                let src = oldDir.appendingPathComponent(filename)
                let dst = newDir.appendingPathComponent(filename)
                if fileManager.fileExists(atPath: src.path), !fileManager.fileExists(atPath: dst.path) {
                    try fileManager.copyItem(at: src, to: dst)
                }
            }
        } catch {
            // 迁移失败不影响 DeskBridge 正常使用默认配置启动
        }
    }
}
