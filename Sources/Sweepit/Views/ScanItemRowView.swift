import SweepitCore
import SwiftUI

/// One finding on a Safe, Review or Manual page. The row toggles the selection; the size and
/// chevron open the item page. Manual rows have no tick box, so the whole row opens the page.
struct ScanItemRowView: View {
    /// Lines the divider up with the title.
    static let dividerInset: CGFloat = 86
    static let manualDividerInset: CGFloat = SweepitTokens.rowTextInset

    let item: ScanItem
    let selectionState: SelectionState
    /// "3 of 9 selected (…)" while only some children are ticked.
    let partialText: String?
    let insightNote: ItemInsightNote?
    let isOpenNow: Bool
    let onToggle: () -> Void
    let onOpen: () -> Void
    let onReveal: () -> Void

    @State private var isHovered = false

    private var isManual: Bool { item.risk == .manual }

    var body: some View {
        HStack(spacing: 8) {
            if isManual {
                Button(action: onOpen) { summary }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows details")
            } else {
                HStack(spacing: 12) {
                    TickBox(title: item.title, state: selectionState, action: onToggle)
                    summary
                        .accessibilityElement(children: .combine)
                        .onTapGesture(perform: onToggle)
                }
                .disabled(!item.isSelectable)
            }
            if isHovered && item.canRevealInFinder {
                RevealButton(title: item.title, action: onReveal)
            }
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    RowValue(text: item.sizeText)
                    RowChevron()
                }
                .frame(minHeight: SweepitTokens.rowMinHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Details for \(item.title), \(item.sizeText)")
            .help("Show details")
        }
        .padding(.horizontal, SweepitTokens.cardPadding)
        .rowHover()
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Show Details", action: onOpen)
            if item.canRevealInFinder {
                Button("Reveal in Finder", action: onReveal)
            }
        }
    }

    private var summary: some View {
        HStack(spacing: 12) {
            ScanItemIconView(hint: item.iconHint, bundleIdentifierHint: item.bundleIdentifierHint, size: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(item.title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if item.requiresAdmin {
                        Image(systemName: "lock.fill")
                            .font(.subheadline)
                            .foregroundStyle(SweepitColor.muted)
                            .accessibilityLabel("Needs your password")
                            .help("macOS asks for your password, and this is deleted for good")
                    }
                }
                Text(partialText ?? item.subtitle)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(SweepitColor.muted)
                    .lineLimit(1)
                if isOpenNow {
                    OpenNowNote()
                }
                if let insightNote {
                    ItemInsightNoteView(note: insightNote)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
        .frame(minHeight: SweepitTokens.rowMinHeight)
        .contentShape(Rectangle())
    }
}

/// One file or folder inside an item, listed on the item page.
struct ScanChildRowView: View {
    static let dividerInset: CGFloat = 80
    static let manualDividerInset: CGFloat = 50

    let child: ScanChildItem
    /// `nil` for Manual items, which can't be selected.
    let isSelected: Bool?
    let isOpenNow: Bool
    let onToggle: () -> Void
    let onReveal: () -> Void

    @State private var isHovered = false

    private var title: String { ScanIconProvider.displayTitle(for: child) }

    var body: some View {
        HStack(spacing: 8) {
            if let isSelected {
                TickBox(title: title, state: isSelected ? .all : .none, action: onToggle)
                    .padding(.trailing, 4)
            }
            summary.accessibilityElement(children: .combine)
            if isHovered {
                RevealButton(title: title, action: onReveal)
            }
            RowValue(text: ByteFormatting.string(from: child.bytes))
        }
        .padding(.horizontal, SweepitTokens.cardPadding)
        .contentShape(Rectangle())
        // The whole row works as the tick box's label.
        .onTapGesture { if isSelected != nil { onToggle() } }
        .rowHover()
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Reveal in Finder", action: onReveal)
        }
    }

    private var summary: some View {
        HStack(spacing: 12) {
            Image(nsImage: ScanIconProvider.image(for: child))
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let subtitle = ScanIconProvider.subtitle(for: child) {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(SweepitColor.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if isOpenNow {
                    OpenNowNote()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 7)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// Shown when the owning app is running, because the clean skips its files.
struct OpenNowNote: View {
    var body: some View {
        Text("Open now, so it will be skipped")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(SweepitColor.warningText)
            .lineLimit(1)
    }
}

/// Folder button that shows a file or folder in Finder.
struct RevealButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "folder")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Reveal \(title) in Finder")
        .help("Reveal in Finder")
    }
}

extension ScanItem {
    /// Items macOS manages, such as snapshots, have no measured size, so "0 bytes" would be wrong.
    var sizeText: String {
        bytes > 0 ? ByteFormatting.string(from: bytes) : "macOS"
    }

    var canRevealInFinder: Bool {
        guard let first = targetPaths.first else { return false }
        return !first.isEmpty && first != "/"
    }
}
