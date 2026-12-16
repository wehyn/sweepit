import AppKit
import SwiftUI

/// Design tokens matching Sweepit's Option A visual system.
enum SweepitTokens {
    static let panelWidth: CGFloat = 444
    static let panelHeight: CGFloat = 576
    static let cardRadius: CGFloat = 11
    static let controlRadius: CGFloat = 8
    static let outerPadding: CGFloat = 14
    static let cardPadding: CGFloat = 12
    static let stackGap: CGFloat = 10
}

enum SweepitColor {
    /// Emerald green — safe-to-clear storage items and primary storage actions.
    static let safe = Color(nsColor: .dynamic(
        light: NSColor(srgbRed: 0.00, green: 0.612, blue: 0.463, alpha: 1),
        dark: NSColor(srgbRed: 0.094, green: 0.725, blue: 0.569, alpha: 1)
    ))

    static let safeButton = Color(nsColor: .dynamic(
        light: NSColor(srgbRed: 0.00, green: 0.522, blue: 0.396, alpha: 1),
        dark: NSColor(srgbRed: 0.063, green: 0.620, blue: 0.482, alpha: 1)
    ))

    /// Warm amber — items that should be reviewed before moving to Trash.
    static let review = Color(nsColor: .dynamic(
        light: NSColor(srgbRed: 0.851, green: 0.467, blue: 0.024, alpha: 1),
        dark: NSColor(srgbRed: 0.941, green: 0.604, blue: 0.169, alpha: 1)
    ))

    /// macOS system blue — reserved for live telemetry (CPU, network, top process).
    static let live = Color(nsColor: .dynamic(
        light: NSColor(srgbRed: 0.039, green: 0.518, blue: 1.00, alpha: 1),
        dark: NSColor(srgbRed: 0.231, green: 0.620, blue: 1.00, alpha: 1)
    ))

    /// System indigo — secondary telemetry tint (e.g. wired memory segment).
    static let liveSecondary = Color(nsColor: .dynamic(
        light: NSColor(srgbRed: 0.345, green: 0.337, blue: 0.839, alpha: 1),
        dark: NSColor(srgbRed: 0.451, green: 0.443, blue: 0.941, alpha: 1)
    ))

    /// macOS system red — critical load, critical memory pressure, or critical thermal state.
    static let critical = Color(nsColor: .dynamic(
        light: NSColor(srgbRed: 0.882, green: 0.192, blue: 0.165, alpha: 1),
        dark: NSColor(srgbRed: 1.00, green: 0.322, blue: 0.286, alpha: 1)
    ))

    static let kept = Color.primary.opacity(0.32)
    static let keptSecondary = Color.primary.opacity(0.17)
    static let track = Color.primary.opacity(0.08)
    static let cardFill = Color.primary.opacity(0.048)
    static let controlFill = Color.primary.opacity(0.085)
    static let activeTab = Color(nsColor: .dynamic(
        light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14)
    ))
    static let hairline = Color.primary.opacity(0.09)
}

private extension NSColor {
    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua]) {
            case .darkAqua: dark
            default: light
            }
        }
    }
}

struct SweepitCardModifier: ViewModifier {
    var padding: CGFloat = SweepitTokens.cardPadding

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: SweepitTokens.cardRadius, style: .continuous)
                    .fill(SweepitColor.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SweepitTokens.cardRadius, style: .continuous)
                    .strokeBorder(SweepitColor.hairline, lineWidth: 0.5)
            )
    }
}

extension View {
    func sweepitCard(padding: CGFloat = SweepitTokens.cardPadding) -> some View {
        modifier(SweepitCardModifier(padding: padding))
    }
}
