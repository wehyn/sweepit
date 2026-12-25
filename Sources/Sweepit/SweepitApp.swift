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
        Self.raiseOpenFileLimit()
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

    /// Apps start with 256 open files. A clean keeps one open per folder level, so very deep trees need more.
    private static func raiseOpenFileLimit() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        limit.rlim_cur = max(limit.rlim_cur, min(limit.rlim_max, 10_240))
        setrlimit(RLIMIT_NOFILE, &limit)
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
