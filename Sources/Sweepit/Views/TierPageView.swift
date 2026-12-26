import SweepitCore
import SwiftUI

/// Everything found in one risk tier, with tick boxes for the tiers Sweepit can clean.
struct TierPageView: View {
    @Bindable var model: AppModel
    let tier: RiskTier

    @State private var conflicts: [RunningAppConflict] = []

    private var items: [ScanItem] { model.scanSnapshot.items(for: tier) }

    var body: some View {
        let items = items
        PanelPageScaffold(title: tier.shortTitle, subtitle: subtitle(for: items)) {
            if items.isEmpty {
                emptyState.sweepitCard(padding: 0)
            } else {
                if tier != .manual {
                    selectionCaption(for: items)
                }
                list(of: items)
            }
        }
        .task(id: items) {
            // The notes of the last check stay until this one is done, so rows don't flicker.
            guard let found = await model.openAppConflicts(for: items) else { return }
            conflicts = found
        }
    }

    private func subtitle(for items: [ScanItem]) -> String {
        switch tier {
        case .safe:
            return "Deleted for good. The space is free right away."
        case .review:
            return reviewSubtitle(for: items)
        case .manual:
            return "Sweepit won't touch these. Clean them up in their own app or in macOS."
        }
    }

    private func reviewSubtitle(for items: [ScanItem]) -> String {
        let outlook = items.removalOutlook(trashReviewItems: model.trashReviewItems)
        guard model.trashReviewItems else {
            return switch outlook {
            case .allToTrash: "Goes to the Trash, even though Move to Trash is off in Settings."
            case .mixed: "Deleted for good, because Move to Trash is off in Settings. Some items still go to the Trash."
            case .allForGood: "Deleted for good, because Move to Trash is off in Settings."
            }
        }
        // Everything here that is deleted for good is either locked or the Trash itself.
        let exception = switch (items.contains(where: \.isTrash), items.contains(where: \.requiresAdmin)) {
        case (true, true): "What's already in the Trash and items with a lock are deleted for good."
        case (true, false): "What's already in the Trash is deleted for good."
        case (false, true): "Items with a lock are deleted for good."
        case (false, false): ""
        }
        guard outlook != .allForGood else { return exception }
        return "Goes to the Trash. Empty it to free the space. \(exception)".trimmingCharacters(in: .whitespaces)
    }

    private func selectionCaption(for items: [ScanItem]) -> some View {
        let selectable = items.filter(\.isSelectable)
        let states = selectable.map(model.selectionState(for:))
        let partial = states.count { $0 == .partial }
        let text = "\(states.count { $0 == .all }) of \(selectable.count) selected"

        return SectionCaption(text: partial > 0 ? "\(text), \(partial) partly" : text) {
            Button(model.isAllSelected(in: tier) ? "Deselect All" : "Select All") {
                model.toggleAll(in: tier)
            }
            .linkButton()
            .disabled(!model.canToggleAll(in: tier))
            .help(items.contains(where: \.isSelectedOnlyByHand) ? "Select All leaves the Trash for you to tick" : "")
        }
    }

    private func list(of items: [ScanItem]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                if item.id != items.first?.id {
                    RowDivider(leading: tier == .manual ? ScanItemRowView.manualDividerInset : ScanItemRowView.dividerInset)
                }
                ScanItemRowView(
                    item: item,
                    selectionState: model.selectionState(for: item),
                    partialText: model.partialSelectionText(for: item),
                    insightNote: model.insightNote(for: item),
                    isOpenNow: tier != .manual && conflicts.coverAll(of: item),
                    onToggle: { model.toggleSelection(for: item) },
                    onOpen: { model.open(.item(item.id)) },
                    onReveal: { model.revealInFinder(item) }
                )
            }
        }
        .sweepitCard(padding: 0)
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.isScanning {
            PanelMessage(
                title: "Scanning…",
                message: model.totalProbes > 0
                    ? "Checked \(model.completedProbes) of \(model.totalProbes) places."
                    : "Checking caches, logs, the Trash and developer files."
            )
        } else {
            PanelMessage(systemImage: "checkmark", title: "Nothing left here", message: "The last scan found nothing for this list.")
        }
    }
}

// MARK: - Shared with the item page

extension AppModel {
    /// Items whose app is open. Reading the running apps is as slow as comparing them, so both happen in the
    /// background. `nil` when the task was cancelled, because the list has changed or closed by then.
    /// Leaves out command-line tools: finding those is slow, so only the Clean dialog checks them.
    func openAppConflicts(for items: [ScanItem]) async -> [RunningAppConflict]? {
        let detector = reclaimEngine.runningAppDetector
        let bundleIDs = runningBundleIDsProvider
        let appNames = runningAppNamesProvider

        // Not a detached task: a scan can keep every thread those share busy, and the notes would wait for it.
        let conflicts = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: detector.detectConflicts(
                    for: items,
                    runningBundleIDs: bundleIDs(),
                    runningAppNames: appNames()
                ))
            }
        }
        return Task.isCancelled ? nil : conflicts
    }

    /// "3 of 9 selected (1.2 GB)" while only some of an item's children are ticked.
    func partialSelectionText(for item: ScanItem) -> String? {
        guard selectionState(for: item) == .partial else { return nil }
        return "\(childSelectionText(for: item)) (\(ByteFormatting.string(from: selectedBytes(for: item))))"
    }

    func childSelectionText(for item: ScanItem) -> String {
        "\(item.children.count { selectedChildIDs.contains($0.id) }) of \(item.children.count) selected"
    }
}
