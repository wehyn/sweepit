import SweepitCore
import SwiftUI

/// Squarified treemap of one folder level. Safe matches are green, Review matches amber,
/// everything else is neutral. Tiles are flat; the gaps alone keep neighbours apart.
struct DiskTreemapView: View {
    let nodes: [DiskTreeNode]
    let parentPath: String
    let selectedNodeID: String?
    let hoveredNodeID: String?
    let match: (DiskTreeNode) -> DiskReclaimMatch?
    let isQueuedForClean: (DiskTreeNode) -> Bool
    let onHover: (DiskTreeNode, Bool) -> Void
    let onSelect: (DiskTreeNode) -> Void
    let onDrill: (DiskTreeNode) -> Void
    let onReveal: (DiskTreeNode) -> Void
    let onToggleClean: (DiskTreeNode) -> Void

    private static let layout = SquarifiedTreemapLayout()

    var body: some View {
        GeometryReader { geo in
            let bounds = TreemapRect(x: 0, y: 0, width: geo.size.width, height: geo.size.height)
            let tiles = Self.layout.layout(nodes: nodes, in: bounds, parentPath: parentPath)
            ZStack(alignment: .topLeading) {
                ForEach(tiles) { tile in
                    tileView(tile)
                }
            }
        }
    }

    private func tileView(_ tile: TreemapTile) -> some View {
        let node = tile.node
        let gap: CGFloat = 2
        let width = max(0, tile.rect.width - gap)
        let height = max(0, tile.rect.height - gap)
        let reclaim = match(node)
        let isQueued = reclaim != nil && isQueuedForClean(node)

        // Hit-testing modifiers go before `.position`, which would otherwise expand them to the whole map.
        return TreemapTileCell(
            node: node,
            reclaim: reclaim,
            size: CGSize(width: width, height: height),
            isSelected: selectedNodeID == node.id,
            isHovered: hoveredNodeID == node.id,
            isQueued: isQueued
        )
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .onHover { onHover(node, $0) }
        // Select on the first click with no delay; a double-click also drills in. Stacking
        // `onTapGesture(count: 2)` above `onTapGesture` would hold every single click for the
        // system double-click interval.
        .onTapGesture { onSelect(node) }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            if node.isDrillable { onDrill(node) }
        })
        .contextMenu {
            if node.isDrillable {
                Button("Open") { onDrill(node) }
            }
            if node.kind != .otherGroup {
                Button("Show in Finder") { onReveal(node) }
            }
            if reclaim != nil {
                Divider()
                Button(isQueued ? "Remove from Clean" : "Add to Clean") { onToggleClean(node) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(for: node, reclaim: reclaim, isQueued: isQueued))
        .accessibilityAddTraits(selectedNodeID == node.id ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect(node) }
        .accessibilityActions {
            if node.isDrillable {
                Button("Open") { onDrill(node) }
            }
            if node.kind != .otherGroup {
                Button("Show in Finder") { onReveal(node) }
            }
            if reclaim != nil {
                Button(isQueued ? "Remove from Clean" : "Add to Clean") { onToggleClean(node) }
            }
        }
        .position(x: tile.rect.x + tile.rect.width / 2, y: tile.rect.y + tile.rect.height / 2)
    }

    private func accessibilityLabel(for node: DiskTreeNode, reclaim: DiskReclaimMatch?, isQueued: Bool) -> String {
        var parts = [node.name, ByteFormatting.adaptive(from: node.bytes)]
        if let reclaim { parts.append(reclaim.risk.shortTitle) }
        if isQueued { parts.append("In Clean") }
        return parts.joined(separator: ", ")
    }
}

private struct TreemapTileCell: View {
    let node: DiskTreeNode
    let reclaim: DiskReclaimMatch?
    let size: CGSize
    let isSelected: Bool
    let isHovered: Bool
    let isQueued: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var cornerRadius: CGFloat {
        min(6, min(size.width, size.height) * 0.2)
    }

    private var neutralOpacity: Double {
        let isLight = colorScheme == .light
        if isSelected { return isLight ? 0.24 : 0.36 }
        if isHovered { return isLight ? 0.14 : 0.24 }
        if node.kind == .otherGroup { return isLight ? 0.05 : 0.08 }
        return isLight ? 0.08 : 0.15
    }

    /// Black reads better than white on both the green and the amber, in light and dark.
    private var textColor: Color {
        reclaim == nil ? .primary : .black
    }

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(reclaim?.risk.tint ?? Color.primary.opacity(neutralOpacity))
            .overlay {
                // Coloured tiles get lighter, which keeps their black label readable.
                if reclaim != nil && (isSelected || isHovered) {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.white.opacity(isSelected ? 0.45 : 0.2))
                }
            }
            .overlay {
                // Pale tiles need an edge on a white card.
                if colorScheme == .light && reclaim == nil {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                }
            }
            .overlay(alignment: .topLeading) { label }
            .trueColors()
    }

    /// Only shown when whole lines fit; long names end in an ellipsis.
    @ViewBuilder
    private var label: some View {
        if size.width >= 74 && size.height >= 40 {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 3) {
                    name
                    if isQueued {
                        Spacer(minLength: 0)
                        queuedMark
                    }
                }
                Text(ByteFormatting.adaptive(from: node.bytes))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(textColor.opacity(0.78))
                    .lineLimit(1)
            }
            .padding(6)
        } else if size.width >= 46 && size.height >= 20 {
            name
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
        } else if isQueued && size.width >= 16 && size.height >= 16 {
            queuedMark.padding(2)
        }
    }

    private var name: some View {
        Text(node.name)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(textColor)
            .lineLimit(1)
    }

    private var queuedMark: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(textColor)
    }
}
