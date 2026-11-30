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
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private let appState = AppState()
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var settingsWindow: NSWindow?
    private var suppressNextToggleUntil: TimeInterval = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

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

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        appState.prepareForTermination() ? .terminateNow : .terminateCancel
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
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let initialSize = NSSize(width: 840, height: 580)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "DeskBridge"
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 760, height: 520)
        window.isReleasedWhenClosed = false
        window.delegate = self

        let hosting = NSHostingController(
            rootView: SettingsWindowView()
                .environment(appState)
                .frame(minWidth: 760, minHeight: 520)
        )
        window.contentViewController = hosting

        if let visibleFrame = (preferredScreen ?? NSScreen.main)?.visibleFrame {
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

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === settingsWindow else {
            return
        }
        settingsWindow?.contentViewController = nil
        settingsWindow = nil
        appState.setSettingsWindowOpen(false)
    }
}
