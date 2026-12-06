import AppKit
import SwiftUI

@main
struct DeskBridgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate, NSToolbarDelegate {
    private static let sidebarToggleItemID = NSToolbarItem.Identifier("com.songh.deskbridge.sidebarToggle")

    private let appState = AppState()
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var settingsWindow: NSWindow?
    private var suppressNextToggleUntil: TimeInterval = 0
    private var screenChangeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        appState.onIconVisibilityChanged = { [weak self] showMenuBar, showDock in
            self?.applyIconVisibility(
                showMenuBar: showMenuBar,
                showDock: showDock,
                preserveOpenWindow: true
            )
        }

        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.clampSettingsWindowToScreenIfNeeded()
            }
        }

        let showMenuBar = appState.configuration.showMenuBarIcon
        let showDock = appState.configuration.showDockIcon
        applyIconVisibility(
            showMenuBar: showMenuBar,
            showDock: showDock,
            preserveOpenWindow: false
        )

        if !showMenuBar && !showDock {
            openSettingsWindow(preferredScreen: NSScreen.main)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettingsWindow(preferredScreen: NSScreen.main)
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        appState.prepareForTermination() ? .terminateNow : .terminateCancel
    }

    private func applyIconVisibility(showMenuBar: Bool, showDock: Bool, preserveOpenWindow: Bool) {
        if showMenuBar {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                if let button = item.button {
                    let image = NSImage(systemSymbolName: "display.2", accessibilityDescription: "DeskBridge")
                    image?.isTemplate = true
                    button.image = image
                    button.toolTip = "DeskBridge"
                    button.target = self
                    button.action = #selector(togglePopover(_:))
                    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                }
                statusItem = item
            }
        } else {
            closePopover(nil)
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        }

        let targetPolicy: NSApplication.ActivationPolicy = showDock ? .regular : .accessory
        let currentWindow = settingsWindow ?? NSApp.keyWindow ?? NSApp.mainWindow
        let wasVisible = preserveOpenWindow && (currentWindow?.isVisible == true)

        if NSApp.activationPolicy() != targetPolicy {
            if !NSApp.setActivationPolicy(targetPolicy) {
                appState.errorMessage = "无法更新程序坞图标显示状态。"
                return
            }
        }

        if wasVisible, let window = currentWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            DispatchQueue.main.async { [weak window] in
                guard let window, !window.isVisible else { return }
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        let now = ProcessInfo.processInfo.systemUptime
        if now < suppressNextToggleUntil {
            suppressNextToggleUntil = 0
            return
        }

        guard let button = (sender as? NSStatusBarButton) ?? statusItem?.button else {
            return
        }

        if popover?.isShown == true {
            closePopover(sender)
        } else {
            showPopover(relativeTo: button)
        }
    }

    private func showPopover(relativeTo button: NSStatusBarButton) {
        popover?.close()

        let hosting = NSHostingController(
            rootView: MenuPanelView(onOpenSettings: { [weak self] in
                let screen = button.window?.screen
                self?.closePopover(nil)
                self?.openSettingsWindow(preferredScreen: screen)
            })
            .environment(appState)
        )
        hosting.sizingOptions = [.preferredContentSize]

        let newPopover = NSPopover()
        newPopover.behavior = .transient
        newPopover.animates = true
        newPopover.delegate = self
        newPopover.contentViewController = hosting
        popover = newPopover

        newPopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        newPopover.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func closePopover(_ sender: AnyObject?) {
        popover?.performClose(sender)
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        if NSApp.modalWindow != nil || popover.contentViewController?.view.window?.attachedSheet != nil {
            return false
        }
        return true
    }

    func popoverDidClose(_ notification: Notification) {
        if let buttonFrame = statusItem?.button?.window?.frame,
           buttonFrame.contains(NSEvent.mouseLocation) {
            suppressNextToggleUntil = ProcessInfo.processInfo.systemUptime + 0.25
        }
        popover?.contentViewController = nil
        popover = nil
        appState.setMenuPopoverOpen(false)
    }

    private func openSettingsWindow(preferredScreen: NSScreen?) {
        if let window = settingsWindow {
            clampSettingsWindowToScreenIfNeeded()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let targetScreen = preferredScreen ?? NSScreen.main ?? NSScreen.screens.first
        let initialSize = Self.recommendedWindowSize(for: targetScreen?.visibleFrame)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "DeskBridge"
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 640, height: 480)
        window.isReleasedWhenClosed = false
        window.delegate = self

        let toolbar = NSToolbar(identifier: "com.songh.deskbridge.settingsToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        let hosting = NSHostingController(
            rootView: SettingsWindowView()
                .environment(appState)
        )
        // 禁用每帧向 NSWindow 反推 min/max/intrinsicContentSize，消除动画期间全树重复测量卡顿
        hosting.sizingOptions = []
        window.contentViewController = hosting

        if let visibleFrame = targetScreen?.visibleFrame {
            let origin = NSPoint(
                x: visibleFrame.midX - initialSize.width / 2,
                y: visibleFrame.midY - initialSize.height / 2
            )
            window.setFrame(NSRect(origin: origin, size: initialSize), display: false)
        } else {
            window.setContentSize(initialSize)
            window.center()
        }

        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func recommendedWindowSize(for visibleFrame: NSRect?) -> NSSize {
        guard let visibleFrame else {
            return NSSize(width: 880, height: 620)
        }
        let maxAllowedWidth = max(640, visibleFrame.width - 48)
        let maxAllowedHeight = max(480, visibleFrame.height - 48)
        let targetWidth = min(max((visibleFrame.width * 0.58).rounded(), 760), min(1060, maxAllowedWidth))
        let targetHeight = min(max((visibleFrame.height * 0.74).rounded(), 540), min(780, maxAllowedHeight))
        return NSSize(width: targetWidth, height: targetHeight)
    }

    private func clampSettingsWindowToScreenIfNeeded() {
        guard let window = settingsWindow,
              let visibleFrame = (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            return
        }
        var frame = window.frame
        let maxW = max(window.minSize.width, visibleFrame.width - 24)
        let maxH = max(window.minSize.height, visibleFrame.height - 24)
        var changed = false
        if frame.width > maxW {
            frame.size.width = maxW
            changed = true
        }
        if frame.height > maxH {
            frame.size.height = maxH
            changed = true
        }
        if frame.maxX > visibleFrame.maxX {
            frame.origin.x = max(visibleFrame.minX, visibleFrame.maxX - frame.width)
            changed = true
        }
        if frame.minX < visibleFrame.minX {
            frame.origin.x = visibleFrame.minX
            changed = true
        }
        if frame.maxY > visibleFrame.maxY {
            frame.origin.y = max(visibleFrame.minY, visibleFrame.maxY - frame.height)
            changed = true
        }
        if frame.minY < visibleFrame.minY {
            frame.origin.y = visibleFrame.minY
            changed = true
        }
        if changed {
            window.setFrame(frame, display: true, animate: true)
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === settingsWindow else {
            return
        }
        settingsWindow?.contentViewController = nil
        settingsWindow = nil
        appState.setSettingsWindowOpen(false)
    }

    @objc private func toggleSettingsSidebar(_ sender: AnyObject?) {
        withAnimation(.snappy(duration: 0.20, extraBounce: 0)) {
            appState.isSidebarVisible.toggle()
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.sidebarToggleItemID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.sidebarToggleItemID]
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard itemIdentifier == Self.sidebarToggleItemID else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = "边栏"
        item.paletteLabel = "切换边栏"
        item.toolTip = "显示或隐藏边栏"
        item.isNavigational = true
        let button = NSButton(
            image: NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "切换边栏") ?? NSImage(),
            target: self,
            action: #selector(toggleSettingsSidebar(_:))
        )
        button.bezelStyle = .toolbar
        item.view = button
        return item
    }
}
