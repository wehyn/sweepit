import AppKit
import SweepitCore
import SwiftUI

/// Disk map page: title, breadcrumbs and folder picker, the treemap, and details of one block.
/// The treemap needs a fixed area, so this page fills the panel instead of scrolling.
struct DiskMapView: View {
    @Bindable var model: AppModel

    private static let homePath = DiskTreeNode.standardizedPath(NSHomeDirectory())
    private static let libraryPath = DiskTreeNode.standardizedPath(NSHomeDirectory() + "/Library")
    private static let applicationsPath = "/Applications"

    var body: some View {
        VStack(alignment: .leading, spacing: SweepitTokens.cardGap) {
            heading
            navigationBar
            treemapCard
            DiskMapInspectorBar(model: model)
        }
        // Same insets as PanelPageScaffold.
        .padding(.horizontal, SweepitTokens.outerPadding)
        .padding(.top, 2)
        .padding(.bottom, SweepitTokens.outerPadding)
        .onAppear { model.startDiskMapScanIfNeeded() }
    }

    // MARK: - Heading

    private var heading: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Disk map")
                .font(.title.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 6) {
                if isBusy {
                    ProgressView().controlSize(.mini)
                }
                Text(subtitle)
                    .font(.body)
                    .monospacedDigit()
                    .foregroundStyle(SweepitColor.muted)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, SweepitTokens.headingInset)
    }

    private var isBusy: Bool {
        model.isScanningDiskMap || model.loadingDiskMapPath != nil
    }

    private var subtitle: String {
        if isBusy { return progressText }
        guard let node = model.currentDiskMapNode else { return "See what uses space" }
        return "\(ByteFormatting.adaptive(from: node.bytes)) in \(DiskMapFormatting.itemCount(node.itemCount))"
    }

    private var progressText: String {
        if model.loadingDiskMapPath != nil {
            return "Scanning folder…"
        }
        if let snapshot = model.diskMapSnapshot, !snapshot.isComplete, snapshot.totalEntries > 0 {
            let size = ByteFormatting.adaptive(from: snapshot.root.bytes)
            return "Scanning \(snapshot.completedEntries) of \(snapshot.totalEntries) · \(size) so far"
        }
        return "Scanning \(Self.displayName(for: model.diskMapRootPath))…"
    }

    // MARK: - Navigation bar

    private var navigationBar: some View {
        HStack(spacing: 10) {
            breadcrumbs
            rootMenu
        }
        .padding(.leading, SweepitTokens.headingInset)
        .frame(height: 26)
    }

    /// Deep paths scroll sideways and always start at the folder being shown.
    private var breadcrumbs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(Array(model.diskMapDrillStack.enumerated()), id: \.offset) { index, path in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(SweepitColor.muted)
                            .accessibilityHidden(true)
                    }
                    breadcrumb(at: index, path: path)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .defaultScrollAnchor(.trailing)
        .defaultScrollAnchor(.leading, for: .alignment)
        // A new level starts from its own end, wherever the last one was scrolled to.
        .id(model.diskMapDrillStack)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func breadcrumb(at index: Int, path: String) -> some View {
        let levelsUp = model.diskMapDrillStack.count - 1 - index
        let name = Text(Self.displayName(for: path))
        if levelsUp == 0 {
            name
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 170)
        } else {
            Button {
                model.navigateDiskMap(toBreadcrumbAt: index)
            } label: {
                name
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 110)
            }
            .buttonStyle(.link)
            .help(levelsUp == 1 ? "Up one folder (Esc or ←)" : DiskMapFormatting.abbreviatedPath(path))
        }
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
            Text("Change Folder")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .panelButton(.row)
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
        VStack(spacing: 8) {
            cardHeader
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
                        onSelect: { model.selectDiskNode($0) },
                        onDrill: { model.drillIntoDiskNode($0) },
                        onReveal: { model.revealPathInFinder($0.path) },
                        onToggleClean: { model.toggleDiskNodeInClean($0) }
                    )
                } else if model.isLoadingCurrentDiskMapLevel {
                    PanelMessage(
                        title: "Mapping \(Self.displayName(for: model.currentDiskMapPath))…",
                        message: "Counts the space files really use on disk. Links are not followed."
                    )
                } else {
                    PanelMessage(
                        systemImage: "folder",
                        color: SweepitColor.diskMap,
                        title: "Nothing to map here",
                        message: "This folder is empty or Sweepit can't read it."
                    )
                }
            }
            .id(model.currentDiskMapPath)
            .transition(.card)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .smoothly(model.currentDiskMapPath)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sweepitCard(padding: 10)
    }

    private var cardHeader: some View {
        HStack(spacing: 12) {
            legendDot(SweepitColor.safe, "Safe")
            legendDot(SweepitColor.review, "Review")
            legendDot(SweepitColor.kept, "Kept")
            Spacer(minLength: 4)
            permissionNote
        }
        .padding(.horizontal, 4)
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7).trueColors()
            Text(label)
                .font(.subheadline)
                .foregroundStyle(SweepitColor.muted)
        }
    }

    @ViewBuilder
    private var permissionNote: some View {
        if !isBusy, let errors = model.diskMapSnapshot?.permissionErrorCount, errors > 0 {
            HStack(spacing: 4) {
                Image(systemName: "lock.fill")
                    .accessibilityHidden(true)
                Text("\(errors.formatted(.number)) unreadable")
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(SweepitColor.warningText)
            .lineLimit(1)
            .help("\(errors) unreadable item\(errors == 1 ? "" : "s") skipped. Full Disk Access gives a complete map.")
        }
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
