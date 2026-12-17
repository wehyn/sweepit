import Foundation
import Observation
import SweepitCore

/// Inline status after "Free up…" auto-selected items.
struct FreeUpPlanStatus: Equatable {
    let targetBytes: Int64
    let selectedCount: Int
    let plannedBytes: Int64
    let shortfallBytes: Int64
}

/// Observable Milestone 7 state: history, growth notes, planner status, low-space alert and
/// project folders. Mutated only by the `AppModel` extensions in this and sibling files.
@MainActor
@Observable
final class InsightsState {
    var history: HistoryData = .empty
    var itemNotes: [String: ItemInsightNote] = [:]
    var planStatus: FreeUpPlanStatus?

    var lowSpaceAlertEnabled: Bool
    var lowSpaceThreshold: LowSpaceThreshold
    var notificationMessage: String?
    var projectFolders: [String]
    var projectFolderMessage: String?

    let historyStore: HistoryStore
    @ObservationIgnored var lowSpaceState: LowSpaceAlertState
    /// Selection before the current plan, restored by Reset.
    @ObservationIgnored var selectionBeforePlan: (items: Set<String>, children: Set<String>)?
    /// Set while the planner writes the selection so its own edits don't clear the status.
    @ObservationIgnored var isApplyingPlan = false
    @ObservationIgnored var historyTask: Task<Void, Never>?

    init(historyStore: HistoryStore, settings: AppSettingsStore) {
        self.historyStore = historyStore
        self.lowSpaceAlertEnabled = settings.lowSpaceAlertEnabled
        self.lowSpaceThreshold = settings.lowSpaceThreshold
        self.lowSpaceState = LowSpaceAlertState(isLatched: settings.lowSpaceAlertLatched)
        self.projectFolders = settings.projectArtifactFolders
    }
}

// MARK: - History & Trend

extension AppModel {
    /// Loads history off the main actor; the panel never waits on it.
    func loadHistory() {
        let store = insights.historyStore
        insights.historyTask = Task { [weak self] in
            let history = await store.load()
            guard let self else { return }
            self.insights.history = history
        }
    }

    /// Records a complete scan (volume free/used plus each item's size), then refreshes row notes.
    func recordCompletedScan(_ snapshot: ScanSnapshot) {
        guard snapshot.isComplete, volume.totalBytes > 0 else { return }
        let store = insights.historyStore
        let scannedAt = snapshot.scannedAt
        let freeBytes = volume.availableBytes
        let usedBytes = volume.usedBytes
        let itemBytes = Dictionary(snapshot.items.map { ($0.id, $0.bytes) }, uniquingKeysWith: max)
        let previous = insights.historyTask

        insights.historyTask = Task { [weak self] in
            await previous?.value
            let history = await store.record(
                scanAt: scannedAt,
                freeBytes: freeBytes,
                usedBytes: usedBytes,
                itemBytes: itemBytes
            )
            guard let self else { return }
            self.insights.history = history
            // Notes belong to this scan only; a newer scan replaces them.
            guard self.scanSnapshot.scannedAt == scannedAt else { return }
            self.insights.itemNotes = ItemInsights.notes(
                items: snapshot.items,
                history: history,
                cleanRuns: self.operationHistory,
                scannedAt: scannedAt
            )
        }
    }

    var freeSpaceTrend: FreeSpaceTrend {
        FreeSpaceTrend.build(
            samples: insights.history.volume,
            cleanRuns: operationHistory,
            now: Date()
        )
    }

    func insightNote(for item: ScanItem) -> ItemInsightNote? {
        insights.itemNotes[item.id]
    }

    var hasHistory: Bool {
        !insights.history.isEmpty
    }

    /// Deletes `history.json`. The operation log is separate and keeps its own Clear action.
    func forgetHistory() {
        let store = insights.historyStore
        let previous = insights.historyTask
        insights.history = .empty
        insights.itemNotes = [:]
        insights.historyTask = Task { [weak self] in
            await previous?.value
            try? await store.forget()
            // A record that was already in flight may have republished old samples.
            self?.insights.history = .empty
            self?.insights.itemNotes = [:]
        }
    }
}

// MARK: - Free-up planner

extension AppModel {
    var canPlanFreeUp: Bool {
        scanSnapshot.isComplete && !isScanning && !isCleaning && totalReclaimableBytes > 0
    }

    /// Replaces the selection with the planner's pick. Nothing is removed until the user confirms.
    func applyFreeUpPlan(targetGB: Int) {
        guard canPlanFreeUp else { return }
        let plan = FreeUpPlanner.plan(
            targetBytes: Int64(targetGB) * 1_000_000_000,
            candidates: FreeUpPlanner.candidates(from: scanSnapshot.items)
        )

        if insights.planStatus == nil {
            insights.selectionBeforePlan = (selectedItemIDs, selectedChildIDs)
        }
        writeSelectionFromPlanner(
            items: Set(plan.selected.filter { !$0.isChild }.map(\.id)),
            children: Set(plan.selected.filter(\.isChild).map(\.id))
        )
        insights.planStatus = FreeUpPlanStatus(
            targetBytes: plan.targetBytes,
            selectedCount: plan.selected.count,
            plannedBytes: plan.plannedBytes,
            shortfallBytes: plan.shortfallBytes
        )
    }

    /// Restores the selection from before the first auto-select.
    func resetFreeUpPlan() {
        guard let previous = insights.selectionBeforePlan else {
            insights.planStatus = nil
            return
        }
        writeSelectionFromPlanner(items: previous.items, children: previous.children)
        insights.planStatus = nil
        insights.selectionBeforePlan = nil
    }

    /// Called by the selection `didSet`s. Any edit the planner did not make clears its status.
    func selectionDidChange() {
        guard !insights.isApplyingPlan, insights.planStatus != nil else { return }
        insights.planStatus = nil
        insights.selectionBeforePlan = nil
    }

    private func writeSelectionFromPlanner(items: Set<String>, children: Set<String>) {
        insights.isApplyingPlan = true
        defer { insights.isApplyingPlan = false }
        selectedItemIDs = items
        selectedChildIDs = children
    }
}
