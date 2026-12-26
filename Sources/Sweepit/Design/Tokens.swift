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
    static let outerPadding: CGFloat = 16
    static let cardPadding: CGFloat = 16
    /// Headings line up with the content of the cards, so a page has one text edge on each side.
    static let headingInset: CGFloat = cardPadding
    /// Between groups. Things that belong together, such as a caption and its card, are `relatedGap` apart.
    static let stackGap: CGFloat = 20
    static let relatedGap: CGFloat = 8
    /// Between cards of one group.
    static let cardGap: CGFloat = 12
    static let iconSize: CGFloat = 28
    static let iconGap: CGFloat = 12
    /// Where text starts in a row with an icon.
    static let rowTextInset: CGFloat = cardPadding + iconSize + iconGap
    static let rowMinHeight: CGFloat = 56
    static let toolbarHeight: CGFloat = 52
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
    static let warningText = adaptive(light: NSColor(srgbRed: 0.5, green: 0.25, blue: 0, alpha: 1), dark: .systemOrange)
    static let criticalText = adaptive(light: NSColor(srgbRed: 0.769, green: 0, blue: 0.102, alpha: 1), dark: .systemRed)

    /// Light mode only: a pale wash over the window's glass, so text stays readable on any wallpaper.
    /// The glass still shows through. Dark glass needs none.
    static let panelSurface = adaptive(light: NSColor(white: 0.94, alpha: 0.75), dark: .clear)
    static let card = adaptive(light: NSColor(white: 1, alpha: 0.8), dark: .quaternarySystemFill)
    static let cardEdge = adaptive(light: NSColor(white: 0, alpha: 0.08), dark: .clear)
    static let cardEdgeIncreasedContrast = adaptive(light: NSColor(white: 0, alpha: 0.5), dark: .clear)
    /// Link buttons in light mode, where the system's link blue is too light on the panel.
    static let link = Color(nsColor: darkBlue)
    static let accentText = adaptive(light: darkBlue, dark: .controlAccentColor)
    private static let darkBlue = NSColor(srgbRed: 0, green: 0.29, blue: 0.72, alpha: 1)

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    static let kept = Color.primary.opacity(0.32)
    static let keptSecondary = Color.primary.opacity(0.17)
    static let track = adaptive(light: NSColor(white: 0, alpha: 0.09), dark: .tertiarySystemFill)
    /// Around small shapes in the track colour, which is too faint to see on its own in light mode.
    static let trackEdge = adaptive(light: NSColor(white: 0, alpha: 0.45), dark: .clear)
    static let rowHover = adaptive(light: NSColor(white: 0, alpha: 0.06), dark: .quaternarySystemFill)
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
    /// Content card. It is a plain fill: glass is only for the controls floating above.
    func sweepitCard(padding: CGFloat = SweepitTokens.cardPadding) -> some View {
        self.padding(padding).modifier(CardBackground())
    }

    func linkButton() -> some View {
        buttonStyle(PanelLinkStyle())
    }
}

extension EnvironmentValues {
    /// Sheets are opaque white in light mode, where a white card would not show.
    @Entry var isOnSheet = false
}

/// The system's link button, darker in light mode. A colour of our own also covers up the disabled look,
/// so disabled links keep the system's.
private struct PanelLinkStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        LinkLabel(configuration: configuration)
    }

    private struct LinkLabel: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            let button = Button(configuration).buttonStyle(.link)
            if isEnabled && colorScheme == .light {
                button.foregroundStyle(SweepitColor.link)
            } else {
                button
            }
        }
    }
}

private struct CardBackground: ViewModifier {
    @Environment(\.isOnSheet) private var isOnSheet
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: SweepitTokens.cardRadius, style: .continuous)
        content
            .background(isOnSheet ? Color(nsColor: .quaternarySystemFill) : SweepitColor.card)
            .clipShape(shape)
            .overlay {
                if !isOnSheet {
                    shape
                        .strokeBorder(contrast == .increased ? SweepitColor.cardEdgeIncreasedContrast : SweepitColor.cardEdge, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
    }
}
