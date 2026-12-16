import SweepitCore
import SwiftUI

/// Squarified treemap of one folder level. Safe matches are emerald, Review matches amber,
/// everything else neutral grey with slight opacity steps so neighbours stay distinct.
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
                ForEach(Array(tiles.enumerated()), id: \.element.id) { rank, tile in
                    tileView(tile, rank: rank)
                }
            }
        }
    }

    private func tileView(_ tile: TreemapTile, rank: Int) -> some View {
        let node = tile.node
        let gap: CGFloat = 1.5
        let width = max(0, tile.rect.width - gap * 2)
        let height = max(0, tile.rect.height - gap * 2)
        let reclaim = match(node)
        let isQueued = reclaim != nil && isQueuedForClean(node)

        // Hit-testing modifiers go before `.position`, which would otherwise expand them to the whole map.
        return TreemapTileCell(
            node: node,
            reclaim: reclaim,
            rank: rank,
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
                Button("Reveal in Finder") { onReveal(node) }
            }
            if reclaim != nil {
                Divider()
                Button(isQueued ? "Remove from Clean" : "Add to Clean") { onToggleClean(node) }
            }
        }
        .position(x: tile.rect.x + tile.rect.width / 2, y: tile.rect.y + tile.rect.height / 2)
    }
}

private struct TreemapTileCell: View {
    let node: DiskTreeNode
    let reclaim: DiskReclaimMatch?
    let rank: Int
    let size: CGSize
    let isSelected: Bool
    let isHovered: Bool
    let isQueued: Bool

    private static let neutralOpacities: [Double] = [0.22, 0.16, 0.13, 0.19, 0.11, 0.15]

    private var cornerRadius: CGFloat {
        min(5, min(size.width, size.height) * 0.2)
    }

    private var fill: Color {
        if let reclaim {
            let base = reclaim.risk == .safe ? SweepitColor.safe : SweepitColor.review
            return base.opacity(isHovered ? 0.95 : (isSelected ? 0.9 : 0.78))
        }
        let base = node.kind == .otherGroup
            ? 0.07
            : Self.neutralOpacities[rank % Self.neutralOpacities.count]
        return Color.primary.opacity(base + (isHovered ? 0.08 : (isSelected ? 0.06 : 0)))
    }

    private var border: Color {
        if isSelected { return reclaim == nil ? Color.primary.opacity(0.7) : .white.opacity(0.95) }
        if isHovered { return reclaim == nil ? Color.primary.opacity(0.4) : .white.opacity(0.65) }
        return reclaim == nil ? Color.primary.opacity(0.1) : .white.opacity(0.18)
    }

    private var textColor: Color {
        reclaim == nil ? .primary : .white
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack(alignment: .topLeading) {
            shape.fill(fill)
            label
            shape.strokeBorder(
                border,
                style: StrokeStyle(
                    lineWidth: isSelected ? 1.5 : (isHovered ? 1 : 0.5),
                    dash: node.kind == .otherGroup && !isSelected ? [3, 2] : []
                )
            )
        }
        .clipShape(shape)
    }

    @ViewBuilder
    private var label: some View {
        if size.width >= 72 && size.height >= 36 {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    Text(node.name)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(textColor)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if isQueued {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                Text(ByteFormatting.adaptive(from: node.bytes))
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(textColor.opacity(0.75))
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
        } else if size.width >= 42 && size.height >= 18 {
            Text(node.name)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .padding(.horizontal, 4.5)
                .padding(.vertical, 3)
        }
    }
}
