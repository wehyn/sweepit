import Foundation
import Observation
import SweepitCore

/// Observable Milestone 7 state: history, growth notes, low-space alert and
/// project folders. Mutated only by the `AppModel` extensions in this and sibling files.
@MainActor
@Observable
final class InsightsState {
    var history: HistoryData = .empty
    var itemNotes: [String: ItemInsightNote] = [:]
    /// Rebuilt when the history or the operation log changes, not on every redraw.
    var trend: FreeSpaceTrend = .empty

    var lowSpaceAlertEnabled: Bool
    var lowSpaceThreshold: LowSpaceThreshold
    var notificationMessage: String?
    var projectFolders: [String]
    var projectFolderMessage: String?
    /// Built-in project folders that exist on this Mac, shown in Settings. `nil` until they were looked up.
    var defaultProjectRoots: [String]?

    let historyStore: HistoryStore
    @ObservationIgnored var lowSpaceState: LowSpaceAlertState
    @ObservationIgnored var historyTask: Task<Void, Never>?
    @ObservationIgnored var projectRootsTask: Task<Void, Never>?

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
            self?.setHistory(history)
        }
    }

    private func setHistory(_ history: HistoryData) {
        insights.history = history
        rebuildFreeSpaceTrend()
    }

    func rebuildFreeSpaceTrend() {
        insights.trend = FreeSpaceTrend.build(
            samples: insights.history.volume,
            cleanRuns: operationHistory,
            now: Date()
        )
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
            self.setHistory(history)
            // The notes need the log of a clean that just ended.
            await self.operationHistoryTask?.value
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
        setHistory(.empty)
        insights.itemNotes = [:]
        insights.historyTask = Task { [weak self] in
            await previous?.value
            try? await store.forget()
            // A record that was already in flight may have republished old samples.
            self?.setHistory(.empty)
            self?.insights.itemNotes = [:]
        }
    }
}
