import AppKit
import Foundation

/// 零系统权限订阅前台活跃应用切换（仅在至少存在一条已启用的按 App 调色规则时开启观察者）。
@MainActor
final class AppColorProfileController {
    private var observer: NSObjectProtocol?
    private let onFrontmostChanged: @MainActor (_ bundleID: String?, _ appName: String?) -> Void

    private(set) var currentBundleID: String?
    private(set) var currentAppName: String?

    init(onFrontmostChanged: @escaping @MainActor (_ bundleID: String?, _ appName: String?) -> Void) {
        self.onFrontmostChanged = onFrontmostChanged
    }

    func updateMonitoring(enabled: Bool) {
        if enabled {
            if observer == nil {
                observer = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] notification in
                    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    let bundleID = app?.bundleIdentifier
                    let appName = app?.localizedName
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.currentBundleID = bundleID
                        self.currentAppName = appName
                        self.onFrontmostChanged(bundleID, appName)
                    }
                }
            }
            let front = NSWorkspace.shared.frontmostApplication
            currentBundleID = front?.bundleIdentifier
            currentAppName = front?.localizedName
        } else {
            shutdown()
            currentBundleID = nil
            currentAppName = nil
        }
    }

    func refreshFrontmostNow() -> (bundleID: String?, appName: String?) {
        let front = NSWorkspace.shared.frontmostApplication
        currentBundleID = front?.bundleIdentifier
        currentAppName = front?.localizedName
        return (currentBundleID, currentAppName)
    }

    func shutdown() {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            self.observer = nil
        }
    }
}
