import AppKit
import SweepitCore
import SwiftUI

struct ScanItemRowView: View {
    let item: ScanItem
    let selectionState: SelectionState
    let selectedBytes: Int64
    let isExpanded: Bool
    let selectedChildIDs: Set<String>
    let insightNote: ItemInsightNote?
    let onToggle: () -> Void
    let onToggleExpand: () -> Void
    let onToggleChild: (ScanChildItem) -> Void
    let onReveal: () -> Void
    let onRevealChild: (ScanChildItem) -> Void

    @State private var isHovered = false

    private var hasChildren: Bool {
        !item.children.isEmpty
    }

    private var checkboxIcon: String {
        switch selectionState {
        case .all: "checkmark.square.fill"
        case .partial: "minus.square.fill"
        case .none: "square"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Button(action: onToggle) {
                    Image(systemName: checkboxIcon)
                        .font(.system(size: 14.5))
                        .foregroundStyle(selectionState == .none ? Color.secondary : SweepitColor.safeButton)
                }
                .buttonStyle(.plain)

                ScanItemIconView(
                    hint: item.iconHint,
                    bundleIdentifierHint: item.bundleIdentifierHint,
                    size: 22
                )

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(item.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        if item.requiresAdmin {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }
                        if hasChildren {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        }
                        if let insightNote {
                            ItemInsightNoteView(note: insightNote)
                        }
                    }
                    Text(subtitleLine)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if hasChildren {
                        onToggleExpand()
                    } else {
                        onToggle()
                    }
                }

                if isHovered {
                    Button(action: onReveal) {
                        Image(systemName: "folder")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(SweepitColor.controlFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Reveal in Finder")
                }

                Text(ByteFormatting.string(from: item.bytes))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7.5)
            .background(isHovered ? SweepitColor.cardFill : .clear)
            .onHover { hovering in
                isHovered = hovering
            }

            if hasChildren && isExpanded {
                VStack(spacing: 0) {
                    ForEach(Array(item.children.enumerated()), id: \.element.id) { index, child in
                        if index > 0 {
                            Divider()
                                .padding(.leading, 56)
                        }
                        ScanChildRowView(
                            child: child,
                            isSelected: selectedChildIDs.contains(child.id),
                            onToggle: { onToggleChild(child) },
                            onReveal: { onRevealChild(child) }
                        )
                    }
                }
                .background(Color.primary.opacity(0.025))
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(SweepitColor.hairline)
                        .frame(height: 0.5)
                }
            }
        }
    }

    private var subtitleLine: String {
        if hasChildren && selectionState == .partial {
            let pickedCount = item.children.count { selectedChildIDs.contains($0.id) }
            return "\(pickedCount) of \(item.children.count) selected (\(ByteFormatting.string(from: selectedBytes)))"
        }
        return item.subtitle
    }
}

struct ScanChildRowView: View {
    let child: ScanChildItem
    let isSelected: Bool
    let onToggle: () -> Void
    let onReveal: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggle) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? SweepitColor.safeButton : .secondary)
            }
            .buttonStyle(.plain)

            Image(nsImage: ScanIconProvider.image(for: child))
                .resizable()
                .interpolation(.high)
                .frame(width: 17, height: 17)

            VStack(alignment: .leading, spacing: 0.5) {
                Text(ScanIconProvider.displayTitle(for: child))
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let subtitle = ScanIconProvider.subtitle(for: child) {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggle)

            if isHovered {
                Button(action: onReveal) {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(SweepitColor.controlFill)
                        )
                }
                .buttonStyle(.plain)
                .help("Reveal \(child.title) in Finder")
            }

            Text(ByteFormatting.string(from: child.bytes))
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 32)
        .padding(.trailing, 11)
        .padding(.vertical, 5.5)
        .background(isHovered ? SweepitColor.cardFill : .clear)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
