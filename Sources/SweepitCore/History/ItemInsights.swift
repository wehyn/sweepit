import Foundation

/// A quiet per-row note in the Clean list. Rows that are fine get no note.
public enum ItemInsightNote: Equatable, Sendable {
    /// Grew by `bytes` over the median of this week's earlier scans.
    case grew(bytes: Int64)
    /// Was cleaned on `cleanedAt` and has grown back to a comparable size.
    case backAfterCleaning(cleanedAt: Date)
}

/// Growth and "back after cleaning" detection over local history. Pure and deterministic.
public enum ItemInsights {
    /// Growth must be at least this many bytes over the median...
    public static let growthMinimumBytes: Int64 = 1_000_000_000
    /// ...and at least this fraction of the median (0.5 = +50%).
    public static let growthMinimumRatio = 0.5
    /// Earlier scans needed before the median means anything.
    public static let growthMinimumPriorSamples = 2
    public static let growthWindow: TimeInterval = 7 * 86_400

    /// A cleaned item counts as back once it holds at least this many bytes...
    public static let backMinimumBytes: Int64 = 500_000_000
    /// ...and at least this fraction of what was freed.
    public static let backMinimumFractionOfFreed = 0.5
    /// Only cleans this recent are considered.
    public static let backWindow: TimeInterval = 30 * 86_400

    /// Notes keyed by `ScanItem.id` for the scan finished at `scannedAt`.
    /// "Back after cleaning" wins over growth because it explains the growth.
    public static func notes(
        items: [ScanItem],
        history: HistoryData,
        cleanRuns: [ReclaimRunSummary],
        scannedAt: Date
    ) -> [String: ItemInsightNote] {
        var result: [String: ItemInsightNote] = [:]
        for item in items where item.isSelectable {
            if let cleanedAt = backAfterCleaning(item: item, cleanRuns: cleanRuns, scannedAt: scannedAt) {
                result[item.id] = .backAfterCleaning(cleanedAt: cleanedAt)
                continue
            }
            let prior = priorSizes(for: item.id, history: history, scannedAt: scannedAt)
            if let growth = notableGrowth(current: item.bytes, priorSizes: prior) {
                result[item.id] = .grew(bytes: growth)
            }
        }
        return result
    }

    /// Sizes from this item's earlier scans in the growth window, excluding the current scan's hour.
    public static func priorSizes(for itemID: String, history: HistoryData, scannedAt: Date) -> [Int64] {
        let windowStart = scannedAt.addingTimeInterval(-growthWindow)
        let currentHour = HistoryData.hourStart(scannedAt)
        return (history.items[itemID] ?? [])
            .filter { $0.date >= windowStart && $0.date < currentHour }
            .map(\.bytes)
    }

    /// Growth over the median of `priorSizes` when it is both ≥ 1 GB and ≥ 50%, else `nil`.
    public static func notableGrowth(current: Int64, priorSizes: [Int64]) -> Int64? {
        guard priorSizes.count >= growthMinimumPriorSamples else { return nil }
        let baseline = median(priorSizes)
        let growth = current - baseline
        guard growth >= growthMinimumBytes,
              Double(growth) >= Double(baseline) * growthMinimumRatio
        else { return nil }
        return growth
    }

    /// Finish date of the latest clean of `item` when what it cleaned has grown back, else `nil`.
    ///
    /// Only trashed or deleted outcomes that freed bytes count. For grouped items, only the children
    /// that were cleaned are compared, so untouched siblings never make an item look "back".
    public static func backAfterCleaning(
        item: ScanItem,
        cleanRuns: [ReclaimRunSummary],
        scannedAt: Date
    ) -> Date? {
        let windowStart = scannedAt.addingTimeInterval(-backWindow)
        let childPrefix = item.id + "::"

        let latest = cleanRuns
            .filter { $0.finishedAt >= windowStart && $0.finishedAt < scannedAt }
            .sorted { $0.finishedAt > $1.finishedAt }
            .lazy
            .compactMap { run -> (Date, [ReclaimTargetOutcome])? in
                let cleaned = run.outcomes.filter { outcome in
                    (outcome.disposition == .trashed || outcome.disposition == .deleted)
                        && outcome.bytesFreed > 0
                        && (outcome.itemID == item.id || outcome.itemID.hasPrefix(childPrefix))
                }
                return cleaned.isEmpty ? nil : (run.finishedAt, cleaned)
            }
            .first

        guard let (cleanedAt, outcomes) = latest else { return nil }

        let freed = outcomes.reduce(Int64(0)) { $0 + $1.bytesFreed }
        let current: Int64
        if item.children.isEmpty {
            current = item.bytes
        } else {
            let cleanedIDs = Set(outcomes.map(\.itemID))
            current = item.children
                .filter { cleanedIDs.contains($0.id) }
                .reduce(0) { $0 + $1.bytes }
        }

        guard current >= backMinimumBytes,
              Double(current) >= Double(freed) * backMinimumFractionOfFreed
        else { return nil }
        return cleanedAt
    }

    static func median(_ values: [Int64]) -> Int64 {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return sorted[mid - 1] / 2 + sorted[mid] / 2
        }
        return sorted[mid]
    }
}
