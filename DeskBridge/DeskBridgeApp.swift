import AppKit
import SwiftUI

@main
struct DeskBridgeApp: App {
    @State private var appState = AppState()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("DeskBridge", systemImage: "display.2") {
            MenuPanelView()
                .environment(appState)
                .onAppear {
                    appDelegate.appState = appState
                }
        }
        .menuBarExtraStyle(.window)

        Window("DeskBridge", id: "settings") {
            SettingsWindowView()
                .environment(appState)
                .frame(minWidth: 760, minHeight: 520)
                .onAppear {
                    appDelegate.appState = appState
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 840, height: 580)
        .defaultLaunchBehavior(.suppressed)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let appState else { return .terminateNow }
        return appState.prepareForTermination() ? .terminateNow : .terminateCancel
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}
