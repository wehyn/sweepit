/// Size and number of places of the current selection.
public struct SelectionTotals: Equatable, Sendable {
    public var bytes: Int64 = 0
    /// An item counts once, even when only some of its children are selected.
    public var itemCount = 0
}

extension ScanSnapshot {
    /// - Parameters:
    ///   - itemIDs: Selected items that have no children.
    ///   - childIDs: Selected children of the other items.
    public func selectionTotals(itemIDs: Set<String>, childIDs: Set<String>) -> SelectionTotals {
        var totals = SelectionTotals()
        for item in items where item.isSelectable {
            if item.children.isEmpty {
                guard itemIDs.contains(item.id) else { continue }
                totals.bytes += item.bytes
                totals.itemCount += 1
            } else {
                var hasSelectedChild = false
                for child in item.children where childIDs.contains(child.id) {
                    totals.bytes += child.bytes
                    hasSelectedChild = true
                }
                if hasSelectedChild { totals.itemCount += 1 }
            }
        }
        return totals
    }
}
