import Testing
@testable import SweepitCore

@Suite("SelectionTotals")
struct SelectionTotalsTests {
    private static func item(_ id: String, _ risk: RiskTier, _ bytes: Int64, children: [ScanChildItem] = []) -> ScanItem {
        ScanItem(
            id: id, title: id, subtitle: "", risk: risk, category: .caches, bytes: bytes,
            itemCount: 1, targetPaths: ["/\(id)"], children: children, iconHint: .cache
        )
    }

    private let snapshot = ScanSnapshot(
        items: [
            item("safe", .safe, 100),
            item("safeGroup", .safe, 60, children: [
                ScanChildItem(id: "a", title: "a", path: "/a", bytes: 10),
                ScanChildItem(id: "b", title: "b", path: "/b", bytes: 20),
                ScanChildItem(id: "c", title: "c", path: "/c", bytes: 30)
            ]),
            item("review", .review, 1_000),
            item("manual", .manual, 5_000)
        ],
        completedProbes: 1, totalProbes: 1, isComplete: true
    )

    @Test("Safe only")
    func safeOnly() {
        let totals = snapshot.selectionTotals(itemIDs: ["safe"], childIDs: ["a", "b", "c"])
        #expect(totals == SelectionTotals(bytes: 160, itemCount: 2))
        #expect(totals.bytes == snapshot.safeBytes)
    }

    @Test("Safe and Review together match everything found")
    func safeAndReview() {
        let totals = snapshot.selectionTotals(itemIDs: ["safe", "review"], childIDs: ["a", "b", "c"])
        #expect(totals.bytes == snapshot.reclaimableBytes)
        #expect(totals.itemCount == snapshot.cleanableItemCount)
    }

    @Test("A partly ticked item adds only its ticked children and counts once")
    func partlyTicked() {
        let totals = snapshot.selectionTotals(itemIDs: [], childIDs: ["a", "c"])
        #expect(totals == SelectionTotals(bytes: 40, itemCount: 1))
    }

    @Test("Nothing selected")
    func nothingSelected() {
        #expect(snapshot.selectionTotals(itemIDs: [], childIDs: []) == SelectionTotals())
    }

    @Test("Nothing found, with IDs left over from an earlier scan")
    func nothingFound() {
        let empty = ScanSnapshot(items: [], completedProbes: 1, totalProbes: 1, isComplete: true)
        #expect(empty.selectionTotals(itemIDs: ["safe"], childIDs: ["a"]) == SelectionTotals())
    }

    @Test("Manual items and IDs of items with children never count")
    func ignoredIDs() {
        #expect(snapshot.selectionTotals(itemIDs: ["manual", "safeGroup"], childIDs: []) == SelectionTotals())
    }
}
