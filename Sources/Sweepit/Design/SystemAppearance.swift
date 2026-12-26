import AppKit
import SwiftUI

extension View {
    /// Keeps the window in the Mac's light or dark setting. macOS can hand the menu bar panel the other
    /// one, which puts black text on dark glass.
    func followsSystemAppearance() -> some View {
        background(SystemAppearanceReader())
    }
}

private struct SystemAppearanceReader: NSViewRepresentable {
    func makeNSView(context: Context) -> SystemAppearanceView { SystemAppearanceView() }
    func updateNSView(_ view: SystemAppearanceView, context: Context) {}
}

final class SystemAppearanceView: NSView {
    private var observations: [NSKeyValueObservation] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observations = []
        guard let window else { return }
        // The window is watched too, because macOS may change it again each time the panel opens.
        observations = [
            NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.matchSystem() }
            },
            window.observe(\.effectiveAppearance) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.matchSystem() }
            }
        ]
        matchSystem()
    }

    private func matchSystem() {
        guard let window else { return }
        let system = NSApp.effectiveAppearance
        guard Self.isDark(window.effectiveAppearance) != Self.isDark(system) else { return }
        window.appearance = system
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}
