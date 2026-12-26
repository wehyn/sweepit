extension [RunningAppConflict] {
    /// `true` when the clean would skip the whole item, not just some of its children.
    ///
    /// Compares IDs instead of counting, because a page keeps the conflicts of an earlier scan until the
    /// new ones are ready, and the item may hold other children by then.
    public func coverAll(of item: ScanItem) -> Bool {
        let own = filter { $0.itemID == item.id }
        guard !item.children.isEmpty else { return own.contains { $0.childID == nil } }
        guard own.count >= item.children.count else { return false }
        let openChildIDs = Set(own.compactMap(\.childID))
        return item.children.allSatisfy { openChildIDs.contains($0.id) }
    }
}
