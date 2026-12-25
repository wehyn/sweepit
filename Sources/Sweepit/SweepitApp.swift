import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep Sweepit strictly menu-bar-only with no Dock icon or main window.
        NSApp.setActivationPolicy(.accessory)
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
        _model = State(initialValue: AppModel())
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
