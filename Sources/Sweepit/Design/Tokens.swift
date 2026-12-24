import AppKit
import SweepitCore
import SwiftUI

/// Sizes shared by every page of the panel.
enum SweepitTokens {
    static let panelWidth: CGFloat = 432
    static let panelHeight: CGFloat = 644
    /// Same as the sections of a grouped form, which the settings page uses.
    static let cardRadius: CGFloat = 12
    /// Distance from the panel edge to cards, toolbar buttons and the Clean bar.
    static let outerPadding: CGFloat = 14
    /// Headings sit slightly inside the card edge.
    static let headingInset: CGFloat = 6
    static let cardPadding: CGFloat = 14
    static let stackGap: CGFloat = 16
    static let rowMinHeight: CGFloat = 56
    static let toolbarHeight: CGFloat = 60
    static let actionBarHeight: CGFloat = 60
}

/// System colours, so the panel follows light, dark and Increase Contrast by itself.
enum SweepitColor {
    static let safe = Color.green
    static let review = Color.orange
    static let manual = Color.gray
    static let live = Color.blue
    static let liveSecondary = Color.indigo
    static let critical = Color.red

    static let applications = Color.pink
    static let diskMap = Color.blue
    static let activity = Color.indigo
    static let macStatus = Color.teal

    /// Secondary text. The system's own secondary colour is too faint for small text on glass.
    static let muted = Color.primary.opacity(0.72)
    /// Warning text. System orange is too light to read as small text in light mode.
    static let warningText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemOrange
            : NSColor(srgbRed: 0.541, green: 0.278, blue: 0.00, alpha: 1)
    })

    static let kept = Color.primary.opacity(0.32)
    static let keptSecondary = Color.primary.opacity(0.17)
    static let track = Color(nsColor: .tertiarySystemFill)
    static let rowHover = Color(nsColor: .quaternarySystemFill)
}

extension RiskTier {
    var tint: Color {
        switch self {
        case .safe: SweepitColor.safe
        case .review: SweepitColor.review
        case .manual: SweepitColor.manual
        }
    }

    var symbol: String {
        switch self {
        case .safe: "checkmark"
        case .review: "eye"
        case .manual: "info"
        }
    }

    /// Short name for page titles and rows.
    var shortTitle: String {
        switch self {
        case .safe: "Safe"
        case .review: "Review"
        case .manual: "Manual"
        }
    }
}

extension View {
    /// Content card. It is a plain system fill: glass is only for the controls floating above.
    func sweepitCard(padding: CGFloat = SweepitTokens.cardPadding) -> some View {
        self
            .padding(padding)
            .background(Color(nsColor: .quaternarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: SweepitTokens.cardRadius, style: .continuous))
    }
}
