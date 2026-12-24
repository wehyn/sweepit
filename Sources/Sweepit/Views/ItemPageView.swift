import SweepitCore
import SwiftUI

/// Details of one finding: size, location, what cleaning does, and the files or folders inside it.
struct ItemPageView: View {
    @Bindable var model: AppModel
    let itemID: ScanItem.ID

    /// Old logs can hold thousands of files, so only the first few paths are listed.
    private static let maxListedPaths = 3

    @State private var conflicts: [RunningAppConflict] = []

    private var item: ScanItem? { model.scanSnapshot.items.first { $0.id == itemID } }

    var body: some View {
        Group {
            if let item {
                PanelPageScaffold(title: item.title, subtitle: item.subtitle) {
                    details(for: item)
                    if !item.children.isEmpty {
                        childrenCaption(for: item)
                        childrenList(for: item)
                    }
                }
            } else {
                PanelPageScaffold(title: "Details") {
                    missingMessage.sweepitCard(padding: 0)
                }
            }
        }
        .onChange(of: item, initial: true) { _, item in
            conflicts = item.map { model.openAppConflicts(for: [$0]) } ?? []
        }
    }

    @ViewBuilder
    private var missingMessage: some View {
        if model.isScanning {
            PanelMessage(title: "Scanning…", message: "This item shows up again if it's still there.")
        } else {
            PanelMessage(systemImage: "checkmark", title: "This item is gone", message: "The last scan didn't find it. Go back to see what's left.")
        }
    }

    // MARK: - Details

    private func details(for item: ScanItem) -> some View {
        let paths = locationPaths(for: item)

        return RowGroup {
            valueRow("Size", item.bytes > 0 ? item.sizeText : "Managed by macOS")
            if !paths.isEmpty {
                RowDivider(leading: SweepitTokens.cardPadding)
                locationRow(paths)
            }
            if let lastModified = item.lastModified {
                RowDivider(leading: SweepitTokens.cardPadding)
                valueRow("Last changed", lastModified.formatted(date: .abbreviated, time: .omitted))
            }
            RowDivider(leading: SweepitTokens.cardPadding)
            whatHappensRow(for: item)
        }
    }

    private func valueRow(_ title: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            rowTitle(title)
            Spacer()
            RowValue(text: value)
        }
        .padding(.horizontal, SweepitTokens.cardPadding)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private func locationRow(_ paths: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            rowTitle("Location")
            ForEach(paths.prefix(Self.maxListedPaths), id: \.self) { path in
                HStack(spacing: 8) {
                    Text(abbreviated(path))
                        .font(.callout)
                        .foregroundStyle(SweepitColor.muted)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(path)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    RevealButton(title: (path as NSString).lastPathComponent) {
                        model.revealPathInFinder(path)
                    }
                }
            }
            if paths.count > Self.maxListedPaths {
                Text("and \(paths.count - Self.maxListedPaths) more")
                    .font(.callout)
                    .foregroundStyle(SweepitColor.muted)
            }
        }
        .padding(.horizontal, SweepitTokens.cardPadding)
        .padding(.vertical, 11)
    }

    private func whatHappensRow(for item: ScanItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            rowTitle("What happens")
            Text(whatHappens(to: item))
                .font(.callout)
                .foregroundStyle(SweepitColor.muted)
            if item.risk != .manual && conflicts.coverAll(of: item) {
                OpenNowNote()
            }
            if item.permissionErrorCount > 0 {
                Text(permissionText(count: item.permissionErrorCount))
                    .font(.callout)
                    .foregroundStyle(SweepitColor.warningText)
            }
            if let note = model.insightNote(for: item) {
                ItemInsightNoteView(note: note)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, SweepitTokens.cardPadding)
        .padding(.vertical, 11)
    }

    private func rowTitle(_ text: String) -> some View {
        Text(text).font(.body.weight(.medium))
    }

    // MARK: - Wording

    /// Must match what `ReclaimEngine` does with the item.
    private func whatHappens(to item: ScanItem) -> String {
        switch item.risk {
        case .manual:
            return item.bytes > 0
                ? "Sweepit won't touch this. Clean it up in its own app or in macOS."
                : "Sweepit won't touch this. macOS looks after it."
        case .review:
            if item.alwaysMovesToTrash {
                return model.trashReviewItems
                    ? "Goes to the Trash. You can put it back until you empty it."
                    : "Goes to the Trash, even though Move to Trash is off in Settings. You can put it back until you empty it."
            }
            if item.requiresAdmin {
                return model.trashReviewItems
                    ? "Files in your home folder go to the Trash. System files are deleted for good, and macOS asks for your password first."
                    : "Deleted for good. macOS asks for your password before system files are removed."
            }
            return model.trashReviewItems
                ? "Goes to the Trash. You can put it back until you empty it."
                : "Deleted for good, because Move to Trash is off in Settings."
        case .safe:
            if item.category == .trash {
                return "Everything in the Trash is deleted for good. The space is free right away."
            }
            if item.category == .logs {
                return "These old log files are deleted for good. Newer logs stay."
            }
            return item.children.isEmpty
                ? "Everything in this folder is deleted for good. The empty folder stays."
                : "Whatever you select below is deleted for good. The space is free right away."
        }
    }

    private func permissionText(count: Int) -> String {
        let places = count == 1 ? "1 file or folder" : "\(count) files or folders"
        return "Sweepit couldn't read \(places) here, so the real size may be larger."
    }

    /// Children have their own rows, so an item with children shows the folder that holds them all.
    private func locationPaths(for item: ScanItem) -> [String] {
        guard item.canRevealInFinder else { return [] }
        guard let first = item.children.first else { return item.targetPaths }
        var shared = (first.path as NSString).deletingLastPathComponent
        while shared != "/", !item.children.allSatisfy({ $0.path.hasPrefix(shared + "/") }) {
            shared = (shared as NSString).deletingLastPathComponent
        }
        return shared == "/" ? item.targetPaths : [shared]
    }

    private func abbreviated(_ path: String) -> String {
        let home = model.reclaimEngine.environment.homeDirectory
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    // MARK: - Children

    private func childrenCaption(for item: ScanItem) -> some View {
        let count = item.children.count
        let isManual = item.risk == .manual
        let text = isManual
            ? (count == 1 ? "1 item" : "\(count) items")
            : model.partialSelectionText(for: item) ?? model.childSelectionText(for: item)

        return SectionCaption(text: text) {
            if !isManual {
                Button(model.selectionState(for: item) == .all ? "Deselect All" : "Select All") {
                    model.toggleSelection(for: item)
                }
                .buttonStyle(.link)
            }
        }
    }

    private func childrenList(for item: ScanItem) -> some View {
        let isManual = item.risk == .manual
        let openChildIDs = Set(conflicts.compactMap(\.childID))

        return LazyVStack(spacing: 0) {
            ForEach(item.children) { child in
                if child.id != item.children.first?.id {
                    RowDivider(leading: isManual ? ScanChildRowView.manualDividerInset : ScanChildRowView.dividerInset)
                }
                ScanChildRowView(
                    child: child,
                    isSelected: isManual ? nil : model.selectedChildIDs.contains(child.id),
                    isOpenNow: !isManual && openChildIDs.contains(child.id),
                    onToggle: { model.toggleChildSelection(child) },
                    onReveal: { model.revealPathInFinder(child.path) }
                )
            }
        }
        .sweepitCard(padding: 0)
    }
}
