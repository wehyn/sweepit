import Foundation
import Testing
@testable import SweepitCore

private let gb: Int64 = 1_000_000_000

private func candidate(
    _ id: String,
    _ risk: RiskTier,
    _ gigabytes: Double,
    daysIdle: Double? = nil
) -> FreeUpCandidate {
    FreeUpCandidate(
        id: id,
        parentItemID: id,
        isChild: false,
        risk: risk,
        bytes: Int64(gigabytes * 1_000_000_000),
        lastModified: daysIdle.map { Date(timeIntervalSince1970: 1_800_000_000 - $0 * 86_400) }
    )
}

@Suite("FreeUpPlanner")
struct FreeUpPlannerTests {
    @Test("Takes Safe items largest first and stops once the target is reached")
    func safeLargestFirst() {
        let plan = FreeUpPlanner.plan(targetBytes: 5 * gb, candidates: [
            candidate("small", .safe, 1),
            candidate("big", .safe, 4),
            candidate("mid", .safe, 2),
            candidate("review", .review, 50, daysIdle: 100)
        ])
        #expect(plan.selected.map(\.id) == ["big", "mid"])
        #expect(plan.plannedBytes == 6 * gb)
        #expect(plan.reachesTarget)
    }

    @Test("Exact hit selects nothing more")
    func exactHit() {
        let plan = FreeUpPlanner.plan(targetBytes: 10 * gb, candidates: [
            candidate("a", .safe, 6),
            candidate("b", .safe, 4),
            candidate("c", .safe, 3)
        ])
        #expect(plan.selected.map(\.id) == ["a", "b"])
        #expect(plan.plannedBytes == 10 * gb)
        #expect(plan.shortfallBytes == 0)
    }

    @Test("Adds Review items only when Safe falls short, longest-untouched first, unknown age last")
    func reviewOrdering() {
        let plan = FreeUpPlanner.plan(targetBytes: 20 * gb, candidates: [
            candidate("safe", .safe, 5),
            candidate("fresh", .review, 30, daysIdle: 2),
            candidate("unknown", .review, 30),
            candidate("ancient", .review, 8, daysIdle: 400),
            candidate("old", .review, 4, daysIdle: 90)
        ])
        #expect(plan.selected.map(\.id) == ["safe", "ancient", "old", "fresh"])
        #expect(plan.reachesTarget)
    }

    @Test("When the target cannot be reached, selects everything available and reports the shortfall")
    func shortfall() {
        let plan = FreeUpPlanner.plan(targetBytes: 50 * gb, candidates: [
            candidate("a", .safe, 10),
            candidate("b", .review, 15, daysIdle: 30),
            candidate("macos", .manual, 100),
            candidate("empty", .safe, 0)
        ])
        #expect(Set(plan.selected.map(\.id)) == ["a", "b"])
        #expect(plan.plannedBytes == 25 * gb)
        #expect(plan.shortfallBytes == 25 * gb)
        #expect(!plan.reachesTarget)
    }

    @Test("A zero target selects nothing")
    func zeroTarget() {
        #expect(FreeUpPlanner.plan(targetBytes: 0, candidates: [candidate("a", .safe, 1)]).selected.isEmpty)
    }

    @Test("Grouped items contribute their children; manual and empty items contribute nothing")
    func candidatesFromItems() {
        let children = [
            ScanChildItem(id: "g::/a", title: "a", path: "/a", bytes: 3 * gb),
            ScanChildItem(id: "g::/b", title: "b", path: "/b", bytes: 0)
        ]
        let items = [
            ScanItem(id: "g", title: "g", subtitle: "", risk: .review, category: .caches, bytes: 3 * gb, itemCount: 2,
                     targetPaths: ["/a", "/b"], children: children, iconHint: .cache),
            ScanItem(id: "leaf", title: "leaf", subtitle: "", risk: .safe, category: .caches, bytes: gb, itemCount: 1,
                     targetPaths: ["/leaf"], iconHint: .cache),
            ScanItem(id: "snap", title: "snap", subtitle: "", risk: .manual, category: .system, bytes: gb, itemCount: 1,
                     targetPaths: ["/"], iconHint: .timeMachine)
        ]
        let candidates = FreeUpPlanner.candidates(from: items)
        #expect(candidates.map(\.id) == ["g::/a", "leaf"])
        #expect(candidates.first?.isChild == true)
        #expect(candidates.first?.parentItemID == "g")
    }
}
