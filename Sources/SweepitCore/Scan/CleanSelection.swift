import Foundation

public enum SelectionState: Equatable, Sendable {
    case none
    case partial
    case all
}

/// One-click selections offered on the home page.
public enum SelectionPreset: Equatable, Sendable {
    /// Everything in Safe and nothing in Review.
    case safeOnly
    /// Everything in Safe and Review, except items that are only selected by hand.
    case addReview
}

/// What is ticked for the next clean, and the rules for what may be ticked on the user's behalf.
/// Bulk actions never tick an item with `isSelectedOnlyByHand`, but they may untick it.
public struct CleanSelection: Equatable, Sendable {
    /// Selected items that have no children.
    public private(set) var itemIDs: Set<String> = []
    /// Selected children of the other items.
    public private(set) var childIDs: Set<String> = []
    /// `false` until the first scan is complete or the user made a choice. Only until then does a scan
    /// tick Safe items.
    public private(set) var isInitialized = false

    public init() {}

    // MARK: - Reading

    public func state(of item: ScanItem) -> SelectionState {
        guard item.isSelectable else { return .none }
        if item.children.isEmpty {
            return itemIDs.contains(item.id) ? .all : .none
        }
        let count = item.children.count { childIDs.contains($0.id) }
        if count == 0 { return .none }
        return count == item.children.count ? .all : .partial
    }

    /// The selected items, cut down to their ticked children.
    public func items(in snapshot: ScanSnapshot) -> [ScanItem] {
        snapshot.items.filter { state(of: $0) != .none }.map { item in
            item.children.isEmpty ? item : item.keeping(item.children.filter { childIDs.contains($0.id) })
        }
    }

    public func isAllSelected(in risk: RiskTier, of snapshot: ScanSnapshot) -> Bool {
        let items = snapshot.items(for: risk).filter(\.isSelectable)
        let bulk = items.filter { !$0.isSelectedOnlyByHand }
        // With nothing to select in bulk, a tick made by hand can still be cleared.
        guard !bulk.isEmpty else { return items.contains { state(of: $0) == .all } }
        return bulk.allSatisfy { state(of: $0) == .all }
    }

    /// `false` when Select All would do nothing.
    public func canToggleAll(in risk: RiskTier, of snapshot: ScanSnapshot) -> Bool {
        snapshot.items(for: risk).contains(where: Self.isBulkSelectable) || isAllSelected(in: risk, of: snapshot)
    }

    /// The preset to offer, or `nil` when neither would change anything the user can't do by hand.
    public func offeredPreset(in snapshot: ScanSnapshot) -> SelectionPreset? {
        let safe = snapshot.items(for: .safe).filter(Self.isBulkSelectable)
        let review = snapshot.items(for: .review).filter(\.isSelectable)
        guard !review.isEmpty else { return nil }
        let isOnlySafe = safe.allSatisfy { state(of: $0) == .all } && review.allSatisfy { state(of: $0) == .none }
        guard isOnlySafe else { return .safeOnly }
        return review.contains(where: Self.isBulkSelectable) ? .addReview : nil
    }

    // MARK: - Choices by the user

    public mutating func toggle(_ item: ScanItem) {
        guard item.isSelectable else { return }
        isInitialized = true
        set(item, selected: state(of: item) != .all)
    }

    public mutating func toggle(_ child: ScanChildItem) {
        isInitialized = true
        if childIDs.remove(child.id) == nil {
            childIDs.insert(child.id)
        }
    }

    public mutating func toggleAll(in risk: RiskTier, of snapshot: ScanSnapshot) {
        isInitialized = true
        let deselects = isAllSelected(in: risk, of: snapshot)
        for item in snapshot.items(for: risk) where deselects || Self.isBulkSelectable(item) {
            set(item, selected: !deselects)
        }
    }

    public mutating func apply(_ preset: SelectionPreset, to snapshot: ScanSnapshot) {
        isInitialized = true
        for item in snapshot.items(for: .safe) where Self.isBulkSelectable(item) {
            set(item, selected: true)
        }
        for item in snapshot.items(for: .review) {
            switch preset {
            case .safeOnly: set(item, selected: false)
            case .addReview: if Self.isBulkSelectable(item) { set(item, selected: true) }
            }
        }
    }

    // MARK: - Changes that follow from a scan or a clean

    /// Ticks Safe items while the first scan runs, and drops IDs that a complete scan no longer found.
    public mutating func update(with snapshot: ScanSnapshot) {
        if !isInitialized {
            for item in snapshot.items where item.risk == .safe && Self.isBulkSelectable(item) {
                set(item, selected: true)
            }
        }
        // Partial snapshots miss items that are still being scanned, so pruning
        // against them would untick everything on each rescan.
        guard snapshot.isComplete else { return }
        isInitialized = true
        let selectable = snapshot.items.filter(\.isSelectable)
        itemIDs.formIntersection(selectable.filter(\.children.isEmpty).map(\.id))
        childIDs.formIntersection(selectable.flatMap { $0.children.map(\.id) })
    }

    /// Call when the user confirms `plan`. Later scans tick nothing new, and items that are only selected
    /// by hand need a new tick: the Trash may soon hold what this very clean moves there.
    public mutating func didConfirm(_ plan: CleanPlan) {
        isInitialized = true
        for item in plan.items where item.isSelectedOnlyByHand {
            set(item, selected: false)
        }
        // A hand-selected Trash can itself be hidden when a process is using it, so it is absent from
        // `plan.items`. It still must be unticked after this clean, because the next confirmation may
        // otherwise permanently remove the items that this run moved there.
        if plan.conflicts.contains(where: { $0.itemID == ScanItem.trashItemID }) {
            itemIDs.remove(ScanItem.trashItemID)
        }
    }

    private static func isBulkSelectable(_ item: ScanItem) -> Bool {
        item.isSelectable && !item.isSelectedOnlyByHand
    }

    private mutating func set(_ item: ScanItem, selected: Bool) {
        if item.children.isEmpty {
            if selected { itemIDs.insert(item.id) } else { itemIDs.remove(item.id) }
        } else if selected {
            childIDs.formUnion(item.children.map(\.id))
        } else {
            childIDs.subtract(item.children.map(\.id))
        }
    }
}

private extension ScanItem {
    /// The same item with only some of its children.
    func keeping(_ picked: [ScanChildItem]) -> ScanItem {
        ScanItem(
            id: id,
            title: title,
            subtitle: subtitle,
            risk: risk,
            category: category,
            bytes: picked.reduce(0) { $0 + $1.bytes },
            itemCount: picked.count,
            targetPaths: picked.map(\.path),
            children: picked,
            iconHint: iconHint,
            requiresAdmin: requiresAdmin,
            lastModified: lastModified,
            permissionErrorCount: permissionErrorCount,
            alwaysMovesToTrash: alwaysMovesToTrash,
            bundleIdentifierHint: bundleIdentifierHint
        )
    }
}
