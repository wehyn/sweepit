import SweepitCore
import SwiftUI

/// Bottom bar describing the hovered tile, else the pinned (clicked) tile, else the current folder.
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
                Text("Hover a block to inspect it · double-click a folder to open it")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 66, maxHeight: 66)
        .sweepitCard(padding: 9)
    }

    private func content(for node: DiskTreeNode) -> some View {
        let isFolderItself = node.id == folder?.id
        let parentBytes = max(1, folder?.bytes ?? node.bytes)
        let percent = isFolderItself ? 100 : min(100, Double(node.bytes) / Double(parentBytes) * 100)
        let match = model.diskReclaimMatch(for: node)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                icon(for: node)
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(node.name)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let match {
                            riskBadge(match.risk)
                        }
                        Spacer(minLength: 4)
                        Text(ByteFormatting.adaptive(from: node.bytes))
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                        Text(DiskMapFormatting.percent(percent))
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 5) {
                        Text(DiskMapFormatting.abbreviatedPath(node.path))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(DiskMapFormatting.itemCount(node.itemCount))
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            HStack(spacing: 6) {
                if node.isDrillable && !isFolderItself {
                    actionButton("Open", systemImage: "arrow.down.right.square") {
                        model.drillIntoDiskNode(node)
                    }
                }
                if node.kind != .otherGroup {
                    actionButton("Finder", systemImage: "folder") {
                        model.revealPathInFinder(node.path)
                    }
                }
                if let match {
                    cleanButton(for: node, match: match)
                }
                Spacer(minLength: 2)
                if node.kind == .otherGroup {
                    Text("\(node.children.count) small items grouped")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    @ViewBuilder
    private func icon(for node: DiskTreeNode) -> some View {
        if node.kind == .otherGroup {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(SweepitColor.controlFill))
        } else {
            Image(nsImage: ScanIconProvider.fileIcon(forPath: node.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)
        }
    }

    /// Only edits the Clean selection; removal still goes through the Clean tab's confirmation sheet.
    private func cleanButton(for node: DiskTreeNode, match: DiskReclaimMatch) -> some View {
        let isQueued = model.isDiskNodeQueuedForClean(node)
        let tint = match.risk == .safe ? SweepitColor.safe : SweepitColor.review
        return Button {
            model.toggleDiskNodeInClean(node)
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: isQueued ? "checkmark" : "plus")
                    .font(.system(size: 9.5, weight: .bold))
                Text(isQueued ? "In Clean" : "Clean")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(isQueued ? .white : tint)
            .padding(.horizontal, 8)
            .frame(height: 21)
            .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(isQueued ? tint : tint.opacity(0.14)))
        }
        .buttonStyle(.plain)
        .help(isQueued ? "Remove \(match.title) from the Clean selection" : "Add \(match.title) to the Clean selection")
    }

    private func actionButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .medium))
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .padding(.horizontal, 7.5)
            .frame(height: 21)
            .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(SweepitColor.controlFill))
        }
        .buttonStyle(.plain)
    }

    private func riskBadge(_ risk: RiskTier) -> some View {
        let color = risk == .safe ? SweepitColor.safe : SweepitColor.review
        return Text(risk == .safe ? "Safe" : "Review")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(color.opacity(0.14)))
    }
}
