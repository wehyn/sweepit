import AppKit
import SweepitCore
import SwiftUI

/// Explore → Disk map: breadcrumbs + root switcher, treemap card, and the inspector bar.
struct DiskMapView: View {
    @Bindable var model: AppModel

    private static let homePath = DiskTreeNode.standardizedPath(NSHomeDirectory())
    private static let libraryPath = DiskTreeNode.standardizedPath(NSHomeDirectory() + "/Library")
    private static let applicationsPath = "/Applications"

    var body: some View {
        VStack(spacing: 8) {
            navigationBar
            treemapCard
            DiskMapInspectorBar(model: model)
        }
        .onAppear { model.startDiskMapScanIfNeeded() }
    }

    // MARK: - Navigation bar

    private var navigationBar: some View {
        HStack(spacing: 6) {
            if model.diskMapDrillStack.count > 1 {
                Button {
                    model.navigateDiskMapUp()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(SweepitColor.controlFill))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Up one folder (Esc or ←)")
            }
            breadcrumbs
            rootMenu
        }
        .frame(height: 26)
    }

    private var breadcrumbs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(Array(model.diskMapDrillStack.enumerated()), id: \.offset) { index, path in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        let isCurrent = index == model.diskMapDrillStack.count - 1
                        Button {
                            model.navigateDiskMap(toBreadcrumbAt: index)
                        } label: {
                            Text(Self.displayName(for: path))
                                .font(.system(size: 11.5, weight: isCurrent ? .semibold : .medium))
                                .foregroundStyle(isCurrent ? .primary : .secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(isCurrent ? SweepitColor.controlFill : .clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(isCurrent)
                        .id(index)
                    }
                }
                .padding(.horizontal, 2)
            }
            .onChange(of: model.diskMapDrillStack.count) { _, count in
                proxy.scrollTo(count - 1, anchor: .trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rootMenu: some View {
        Menu {
            rootChoice("Home (~)", path: Self.homePath)
            rootChoice("Library", path: Self.libraryPath)
            rootChoice("Applications", path: Self.applicationsPath)
            Divider()
            Button("Choose Folder…") {
                // Let the menu finish dismissing before running the modal open panel.
                Task { @MainActor in chooseRootFolder() }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "folder")
                    .font(.system(size: 10.5, weight: .medium))
                Text(Self.displayName(for: model.diskMapRootPath))
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: 90)
                    .fixedSize()
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Choose which folder to map")
    }

    private func rootChoice(_ title: String, path: String) -> some View {
        Button {
            model.selectDiskMapRoot(path)
        } label: {
            if model.diskMapRootPath == path {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func chooseRootFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Folder to Map"
        panel.prompt = "Map"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: model.diskMapRootPath)
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url {
            model.selectDiskMapRoot(url.path)
        }
    }

    // MARK: - Treemap card

    private var treemapCard: some View {
        VStack(spacing: 7) {
            header
            Group {
                if let node = model.currentDiskMapNode, node.children.contains(where: { $0.bytes > 0 }) {
                    DiskTreemapView(
                        nodes: node.children,
                        parentPath: node.path,
                        selectedNodeID: model.selectedDiskNode?.id,
                        hoveredNodeID: model.hoveredDiskNode?.id,
                        match: { model.diskReclaimMatch(for: $0) },
                        isQueuedForClean: { model.isDiskNodeQueuedForClean($0) },
                        onHover: { model.setDiskNode($0, hovering: $1) },
                        onSelect: { model.selectedDiskNode = $0 },
                        onDrill: { model.drillIntoDiskNode($0) },
                        onReveal: { model.revealPathInFinder($0.path) },
                        onToggleClean: { model.toggleDiskNodeInClean($0) }
                    )
                } else if model.isLoadingCurrentDiskMapLevel {
                    placeholder(
                        systemImage: nil,
                        title: "Mapping \(Self.displayName(for: model.currentDiskMapPath))…",
                        detail: "Sizing by allocated disk blocks, without following symlinks."
                    )
                } else {
                    placeholder(
                        systemImage: "folder",
                        title: "Nothing to map here",
                        detail: "This folder is empty or Sweepit can't read it."
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sweepitCard(padding: 8)
    }

    private var header: some View {
        HStack(spacing: 6) {
            if model.isScanningDiskMap || model.loadingDiskMapPath != nil {
                ProgressView()
                    .controlSize(.mini)
                Text(progressText)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let node = model.currentDiskMapNode {
                Text(ByteFormatting.adaptive(from: node.bytes))
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                Text("· \(DiskMapFormatting.itemCount(node.itemCount))")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let errors = model.diskMapSnapshot?.permissionErrorCount, errors > 0 {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                        .help("\(errors) unreadable item\(errors == 1 ? "" : "s") skipped. Full Disk Access gives a complete map.")
                }
            }
            Spacer(minLength: 4)
            legend
        }
        .padding(.horizontal, 2)
    }

    private var progressText: String {
        if model.loadingDiskMapPath != nil {
            return "Scanning folder…"
        }
        if let snapshot = model.diskMapSnapshot, !snapshot.isComplete, snapshot.totalEntries > 0 {
            let size = ByteFormatting.adaptive(from: snapshot.root.bytes)
            return "Scanning \(snapshot.completedEntries)/\(snapshot.totalEntries) · \(size)"
        }
        return "Scanning \(Self.displayName(for: model.diskMapRootPath))…"
    }

    private var legend: some View {
        HStack(spacing: 7) {
            legendDot(SweepitColor.kept, "Kept")
            legendDot(SweepitColor.safe, "Safe")
            legendDot(SweepitColor.review, "Review")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(SweepitColor.controlFill))
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 3.5) {
            Circle().fill(color).frame(width: 5.5, height: 5.5)
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private func placeholder(systemImage: String?, title: String, detail: String) -> some View {
        VStack(spacing: 7) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func displayName(for path: String) -> String {
        switch path {
        case homePath: "Home"
        case "/": "/"
        default: (path as NSString).lastPathComponent
        }
    }
}

enum DiskMapFormatting {
    static func itemCount(_ count: Int) -> String {
        count == 1 ? "1 item" : "\(count.formatted(.number)) items"
    }

    static func percent(_ value: Double) -> String {
        switch value {
        case 99.95...: "100%"
        case 10...: String(format: "%.0f%%", value)
        case 0.1...: String(format: "%.1f%%", value)
        default: "<0.1%"
        }
    }

    static func abbreviatedPath(_ path: String) -> String {
        let home = DiskTreeNode.standardizedPath(NSHomeDirectory())
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}
