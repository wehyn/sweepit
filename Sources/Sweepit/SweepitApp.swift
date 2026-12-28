import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        UpdateManager.shared.gate.cleaning ? .terminateCancel : .terminateNow
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep Sweepit strictly menu-bar-only with no Dock icon or main window.
        NSApp.setActivationPolicy(.accessory)
        UpdateManager.shared.start()
    }
}

@main
struct SweepitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        #if DEBUG
        let model = DemoMode.isOn ? DemoMode.makeModel() : AppModel()
        _model = State(initialValue: model)
        if DemoMode.isOn {
            Task { @MainActor in DemoMode.startScreenshotIfRequested(model: model) }
        }
        #else
        let model = AppModel()
        _model = State(initialValue: model)
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            PanelRootView(model: model)
        } label: {
            MenuBarGaugeView(
                fillFraction: model.menuBarFillFraction,
                label: model.menuBarLabel
            )
        }
        .menuBarExtraStyle(.window)
    }
}
