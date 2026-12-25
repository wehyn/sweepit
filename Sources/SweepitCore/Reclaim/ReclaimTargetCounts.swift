import Foundation

/// How many targets of a run ended in each way. A target with several outcomes, such as a folder that was
/// cleared except for one locked file, counts once.
public struct ReclaimTargetCounts: Equatable, Sendable {
    public var deleted = 0
    public var trashed = 0
    /// Something was removed, but part of it failed, was skipped or was left when the user pressed Stop.
    public var partly = 0
    public var skipped = 0
    public var failed = 0
    /// Not reached before the user pressed Stop.
    public var notCleaned = 0
}

extension ReclaimTargetOutcome {
    /// `true` for what was left when the user pressed Stop.
    public var wasStoppedByUser: Bool {
        disposition == .skipped && reason == ReclaimEngine.cancelledReason
    }

    public var hasRemovedSomething: Bool {
        disposition == .deleted || disposition == .trashed
    }

    /// Outcomes with the same key are about the same target.
    public var targetKey: String { "\(itemID)\n\(path)" }
}

extension ReclaimRunSummary {
    public var wasStopped: Bool { outcomes.contains(where: \.wasStoppedByUser) }

    public var targetCounts: ReclaimTargetCounts {
        var counts = ReclaimTargetCounts()
        for target in Dictionary(grouping: outcomes, by: \.targetKey).values {
            if let removed = target.first(where: \.hasRemovedSomething) {
                if !target.allSatisfy(\.hasRemovedSomething) {
                    counts.partly += 1
                } else if removed.disposition == .trashed {
                    counts.trashed += 1
                } else {
                    counts.deleted += 1
                }
            } else if target.contains(where: { $0.disposition == .failed }) {
                counts.failed += 1
            } else if target.contains(where: \.wasStoppedByUser) {
                counts.notCleaned += 1
            } else {
                counts.skipped += 1
            }
        }
        return counts
    }

    /// Keys of targets that were only partly removed.
    public var partlyRemovedTargetKeys: Set<String> {
        let removed = Set(outcomes.filter(\.hasRemovedSomething).map(\.targetKey))
        return removed.intersection(outcomes.filter { !$0.hasRemovedSomething }.map(\.targetKey))
    }
}
