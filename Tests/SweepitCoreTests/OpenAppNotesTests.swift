import Testing
@testable import SweepitCore

@Suite("Open now notes")
struct OpenAppNotesTests {
    private func item(_ id: String, children: [String] = []) -> ScanItem {
        ScanItem(
            id: id, title: id, subtitle: "", risk: .safe, category: .caches, bytes: 1, itemCount: 1, targetPaths: ["/\(id)"],
            children: children.map { ScanChildItem(id: $0, title: $0, path: "/\($0)", bytes: 1) }, iconHint: .cache
        )
    }

    private func conflict(_ itemID: String, _ childID: String? = nil) -> RunningAppConflict {
        RunningAppConflict(itemID: itemID, childID: childID, matchedBundleID: "com.example.app", displayName: "App")
    }

    @Test("An item without children is covered only by its own conflict")
    func withoutChildren() {
        #expect([conflict("a")].coverAll(of: item("a")))
        #expect(![conflict("a")].coverAll(of: item("b")))
        #expect(![RunningAppConflict]().coverAll(of: item("a")))
    }

    @Test("An item with children is covered when every child is")
    func withChildren() {
        let group = item("group", children: ["a", "b"])
        #expect([conflict("group", "a"), conflict("group", "b")].coverAll(of: group))
        #expect(![conflict("group", "a")].coverAll(of: group))
        #expect(![conflict("group", "a"), conflict("other", "b")].coverAll(of: group))
    }

    @Test("Conflicts of an earlier scan don't cover an item that holds other children now")
    func earlierScan() {
        let earlier = [conflict("group", "a"), conflict("group", "b")]
        #expect(!earlier.coverAll(of: item("group", children: ["b", "c"])))
        #expect(!earlier.coverAll(of: item("group", children: ["a", "b", "c"])))
        #expect(!earlier.coverAll(of: item("group")))
        #expect(earlier.coverAll(of: item("group", children: ["b"])))
        #expect(![conflict("group")].coverAll(of: item("group", children: ["a"])))
    }
}
