import Foundation

/// One selectable unit for the planner: a leaf `ScanItem`, or one child of a grouped item.
public struct FreeUpCandidate: Equatable, Sendable {
    /// `ScanItem.id` for leaf items, `ScanChildItem.id` for children.
    public let id: String
    public let parentItemID: String
    public let isChild: Bool
    public let risk: RiskTier
    public let bytes: Int64
    public let lastModified: Date?

    public init(
        id: String,
        parentItemID: String,
        isChild: Bool,
        risk: RiskTier,
        bytes: Int64,
        lastModified: Date?
    ) {
        self.id = id
        self.parentItemID = parentItemID
        self.isChild = isChild
        self.risk = risk
        self.bytes = bytes
        self.lastModified = lastModified
    }
}

/// Result of planning toward a target. Only describes a selection; it never removes anything.
public struct FreeUpPlan: Equatable, Sendable {
    public let targetBytes: Int64
    public let selected: [FreeUpCandidate]

    public init(targetBytes: Int64, selected: [FreeUpCandidate]) {
        self.targetBytes = targetBytes
        self.selected = selected
    }

    public var plannedBytes: Int64 {
        selected.reduce(0) { $0 + $1.bytes }
    }

    /// How far the plan falls short of the target (0 when reached).
    public var shortfallBytes: Int64 {
        max(0, targetBytes - plannedBytes)
    }

    public var reachesTarget: Bool {
        shortfallBytes == 0
    }
}

/// Picks the least costly selection that frees a target amount.
///
/// Safe units go first, largest first, so the fewest regenerating caches cover the target.
/// Review units are added only if Safe falls short, longest-untouched first (unknown age last).
/// When everything together is not enough, everything available is selected and the plan
/// reports the shortfall.
public enum FreeUpPlanner {
    public static let presetTargetsGB: [Int] = [5, 10, 20, 50]

    public static func candidates(from items: [ScanItem]) -> [FreeUpCandidate] {
        var result: [FreeUpCandidate] = []
        for item in items where item.isSelectable {
            if item.children.isEmpty {
                result.append(FreeUpCandidate(
                    id: item.id,
                    parentItemID: item.id,
                    isChild: false,
                    risk: item.risk,
                    bytes: item.bytes,
                    lastModified: item.lastModified
                ))
            } else {
                for child in item.children where child.bytes > 0 {
                    result.append(FreeUpCandidate(
                        id: child.id,
                        parentItemID: item.id,
                        isChild: true,
                        risk: item.risk,
                        bytes: child.bytes,
                        lastModified: child.lastModified ?? item.lastModified
                    ))
                }
            }
        }
        return result
    }

    public static func plan(targetBytes: Int64, candidates: [FreeUpCandidate]) -> FreeUpPlan {
        guard targetBytes > 0 else {
            return FreeUpPlan(targetBytes: max(0, targetBytes), selected: [])
        }

        let usable = candidates.filter { $0.risk != .manual && $0.bytes > 0 }
        let safe = usable
            .filter { $0.risk == .safe }
            .sorted { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                return lhs.id < rhs.id
            }
        let review = usable
            .filter { $0.risk == .review }
            .sorted(by: longestUntouchedFirst)

        var selected: [FreeUpCandidate] = []
        var total: Int64 = 0
        for candidate in safe + review {
            if total >= targetBytes { break }
            selected.append(candidate)
            total += candidate.bytes
        }
        return FreeUpPlan(targetBytes: targetBytes, selected: selected)
    }

    private static func longestUntouchedFirst(_ lhs: FreeUpCandidate, _ rhs: FreeUpCandidate) -> Bool {
        switch (lhs.lastModified, rhs.lastModified) {
        case let (l?, r?) where l != r:
            return l < r
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        default:
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.id < rhs.id
        }
    }
}
