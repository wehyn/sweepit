import SweepitCore
import SwiftUI

/// Bottom card describing the hovered tile, else the pinned (clicked) tile, else the current folder.
struct DiskMapInspectorBar: View {
    @Bindable var model: AppModel

    private var folder: DiskTreeNode? {
        model.currentDiskMapNode
    }

    /// Hovered or pinned tile, refreshed from the live tree so sizes stay current while scanning.
    private var inspected: DiskTreeNode? {
        guard let tile = model.hoveredDiskNode ?? model.selectedDiskNode else { return folder }
        return folder?.children.first { $0.id == tile.id } ?? tile
    }

    var body: some View {
        Group {
            if let node = inspected {
                content(for: node)
            } else {
                Text("Point at a block to see details. Double-click a folder to open it.")
                    .font(.subheadline)
                    .foregroundStyle(SweepitColor.muted)
            }
        }
        // Fixed, so the treemap above never changes size while the pointer moves.
        .frame(maxWidth: .infinity)
        .frame(height: 68)
        .sweepitCard(padding: 12)
    }

    private func content(for node: DiskTreeNode) -> some View {
        let isFolderItself = node.id == folder?.id
        return VStack(alignment: .leading, spacing: 10) {
            details(for: node, isFolderItself: isFolderItself)
            actions(for: node, isFolderItself: isFolderItself)
        }
    }

    private func details(for node: DiskTreeNode, isFolderItself: Bool) -> some View {
        let parentBytes = max(1, folder?.bytes ?? node.bytes)
        let percent = isFolderItself ? 100 : min(100, Double(node.bytes) / Double(parentBytes) * 100)

        return HStack(spacing: 10) {
            icon(for: node)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(node.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let match = model.diskReclaimMatch(for: node) {
                        riskBadge(match.risk)
                    }
                }
                Text(DiskMapFormatting.abbreviatedPath(node.path))
                    .font(.subheadline)
                    .foregroundStyle(SweepitColor.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(node.path)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 1) {
                RowValue(text: ByteFormatting.adaptive(from: node.bytes))
                Text("\(DiskMapFormatting.percent(percent)) · \(DiskMapFormatting.itemCount(node.itemCount))")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(SweepitColor.muted)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(height: 32)
    }

    private func actions(for node: DiskTreeNode, isFolderItself: Bool) -> some View {
        HStack(spacing: 6) {
            if node.isDrillable && !isFolderItself {
                Button("Open") { model.drillIntoDiskNode(node) }
            }
            if node.kind != .otherGroup {
                Button("Show in Finder") { model.revealPathInFinder(node.path) }
            }
            // The Trash can only be ticked on its own row, which says that it is deleted for good.
            if let match = model.diskReclaimMatch(for: node), match.scanItemID != ScanItem.trashItemID {
                cleanButton(for: node, match: match)
            }
            Spacer(minLength: 2)
            if node.kind == .otherGroup {
                note("\(node.children.count) small items grouped")
            } else if isFolderItself {
                note("Double-click a folder to open it")
            }
        }
        .panelButton(.row)
        .frame(height: 26)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(SweepitColor.muted)
            .lineLimit(1)
    }

    @ViewBuilder
    private func icon(for node: DiskTreeNode) -> some View {
        if node.kind == .otherGroup {
            TileIcon(systemImage: "square.grid.2x2", color: SweepitColor.manual)
        } else {
            Image(nsImage: ScanIconProvider.fileIcon(forPath: node.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
        }
    }

    /// Only edits the Clean selection; removal still goes through the Clean confirmation.
    private func cleanButton(for node: DiskTreeNode, match: DiskReclaimMatch) -> some View {
        let isQueued = model.isDiskNodeQueuedForClean(node)
        return Button {
            model.toggleDiskNodeInClean(node)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isQueued ? "checkmark" : "plus")
                    .font(.caption.weight(.bold))
                Text(isQueued ? "In Clean" : "Add to Clean")
            }
        }
        .accessibilityAddTraits(isQueued ? .isSelected : [])
        .help(isQueued ? "Remove \(match.title) from the Clean selection" : "Add \(match.title) to the Clean selection")
    }

    /// The colour is only a tint: coloured text this small is hard to read on glass.
    private func riskBadge(_ risk: RiskTier) -> some View {
        Text(risk.shortTitle)
            .font(.subheadline.weight(.medium))
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(risk.tint.opacity(0.28), in: Capsule())
    }
}
