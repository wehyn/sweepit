import SweepitCore
import SwiftUI

// Building blocks shared by every panel page.

/// Scrolling page with a large title. The title moves into the toolbar once it scrolls away.
struct PanelPageScaffold<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder let content: Content

    @State private var isTitleHidden = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: SweepitTokens.stackGap) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.title.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(.body)
                            .foregroundStyle(SweepitColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, SweepitTokens.headingInset)
                content
            }
            .trueColors()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SweepitTokens.outerPadding)
            .padding(.top, 2)
            .padding(.bottom, SweepitTokens.outerPadding)
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 26 } action: { _, hidden in
            isTitleHidden = hidden
        }
        .preference(key: ToolbarTitleKey.self, value: isTitleHidden ? title : "")
    }
}

/// Title the toolbar shows; empty while the page's own large title is visible.
struct ToolbarTitleKey: PreferenceKey {
    static let defaultValue = ""
    static func reduce(value: inout String, nextValue: () -> String) {
        let next = nextValue()
        if !next.isEmpty { value = next }
    }
}

extension View {
    /// Glass brightens the colours placed on it, which turns icons and charts neon in dark mode.
    /// This keeps them as they are. Set it close to
    /// the coloured views: on a whole page it has no effect.
    func trueColors() -> some View {
        environment(\.backgroundMaterial, nil)
    }
}

/// White symbol on a flat coloured tile.
struct TileIcon: View {
    let systemImage: String
    let color: Color
    var size: CGFloat = 28

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
            .fill(color)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

/// Card holding rows. Put `RowDivider` between rows.
struct RowGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity)
            .sweepitCard(padding: 0)
    }
}

struct RowDivider: View {
    /// 54 lines up with text after a 28-point icon; use 14 for rows without one.
    var leading: CGFloat = 54

    var body: some View {
        Divider()
            .padding(.leading, leading)
            .padding(.trailing, SweepitTokens.cardPadding)
    }
}

/// Standard row: optional leading view, title, one-line subtitle and a trailing view.
struct PanelRow<Leading: View, Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            leading
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(SweepitColor.muted)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, SweepitTokens.cardPadding)
        .padding(.vertical, 9)
        .frame(minHeight: SweepitTokens.rowMinHeight)
        .contentShape(Rectangle())
    }
}

/// Trailing size, tabular so columns line up.
struct RowValue: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.body.weight(.medium))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .rollingNumber(text)
    }
}

struct RowChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(SweepitColor.muted)
            .accessibilityHidden(true)
    }
}

/// Whole-row button: hover and press highlight, no other decoration.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .rowHover(isPressed: configuration.isPressed)
    }
}

private struct RowHoverModifier: ViewModifier {
    var isPressed = false
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background(isHovered || isPressed ? SweepitColor.rowHover : .clear)
            .smoothly(isHovered || isPressed, PanelMotion.quick)
            .onHover { isHovered = $0 }
    }
}

extension View {
    func rowHover(isPressed: Bool = false) -> some View {
        modifier(RowHoverModifier(isPressed: isPressed))
    }
}

/// Apple's own button styles, one per role.
enum PanelButtonRole {
    /// The one main action on screen.
    case primary
    case secondary
    /// Small button inside a row or card.
    case row
}

extension View {
    @ViewBuilder
    func panelButton(_ role: PanelButtonRole) -> some View {
        switch role {
        case .primary: buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
        case .secondary: buttonStyle(.bordered).controlSize(.large).buttonBorderShape(.capsule)
        case .row: buttonStyle(.bordered).controlSize(.small).buttonBorderShape(.capsule)
        }
    }
}

/// Caption above a card, with an optional trailing control.
struct SectionCaption<Trailing: View>: View {
    let text: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack {
            Text(text)
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(SweepitColor.muted)
                .rollingNumber(text)
            Spacer()
            trailing
        }
        .padding(.horizontal, SweepitTokens.headingInset)
        .padding(.bottom, -8)
    }
}

extension SectionCaption where Trailing == EmptyView {
    init(text: String) { self.init(text: text) { EmptyView() } }
}

/// Native progress bar used as a level or progress meter.
struct LevelBar: View {
    let fraction: Double
    var color: Color = .accentColor

    var body: some View {
        ProgressView(value: fraction.isFinite ? min(1, max(0, fraction)) : 0)
            .progressViewStyle(.linear)
            .tint(color)
            .smoothly(fraction)
            .accessibilityHidden(true)
    }
}

/// Native tick box that can also show "some of these". Label it for VoiceOver with `title`.
struct TickBox: View {
    let title: String
    let state: SelectionState
    let action: () -> Void

    var body: some View {
        Toggle(sources: sources, isOn: \.self) { Text(title) }
            .toggleStyle(.checkbox)
            .labelsHidden()
    }

    /// AppKit draws a dash when the sources differ. A click sets every source, so only the first acts.
    private var sources: [Binding<Bool>] {
        [
            Binding(get: { state != .none }, set: { _ in action() }),
            Binding(get: { state == .all }, set: { _ in })
        ]
    }
}

/// Coloured status card such as "6.6 GB freed" or a missing permission.
struct NoticeCard<Trailing: View>: View {
    let systemImage: String
    let color: Color
    let title: String
    let message: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            TileIcon(systemImage: systemImage, color: color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(SweepitColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, SweepitTokens.cardPadding)
        .padding(.vertical, 11)
        .background(color.opacity(0.15))
        .sweepitCard(padding: 0)
    }
}

/// Centred message for empty and loading states, placed inside a card or on its own.
struct PanelMessage: View {
    var systemImage: String?
    var color: Color = SweepitColor.safe
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 4) {
            if let systemImage {
                TileIcon(systemImage: systemImage, color: color, size: 44).padding(.bottom, 8)
            } else {
                ProgressView().controlSize(.regular).padding(.bottom, 8)
            }
            Text(title).font(.title3.weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(SweepitColor.muted)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}
