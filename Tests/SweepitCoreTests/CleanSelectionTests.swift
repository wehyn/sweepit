import Foundation
import Testing
@testable import SweepitCore

private func item(
    _ id: String,
    _ risk: RiskTier,
    _ bytes: Int64 = 100,
    children: [ScanChildItem] = [],
    requiresAdmin: Bool = false,
    alwaysMovesToTrash: Bool = false
) -> ScanItem {
    ScanItem(
        id: id, title: id, subtitle: "", risk: risk, category: .caches, bytes: bytes, itemCount: 1,
        targetPaths: children.isEmpty ? ["/\(id)"] : children.map(\.path), children: children, iconHint: .cache,
        requiresAdmin: requiresAdmin, alwaysMovesToTrash: alwaysMovesToTrash
    )
}

private let trash = item(ScanItem.trashItemID, .review, 500)
private let safe = item("safe", .safe)
private let review = item("review", .review)
private let group = item("group", .safe, 30, children: [
    ScanChildItem(id: "a", title: "a", path: "/a", bytes: 10),
    ScanChildItem(id: "b", title: "b", path: "/b", bytes: 20)
])

private func snapshot(_ items: [ScanItem], isComplete: Bool = true) -> ScanSnapshot {
    ScanSnapshot(items: items, completedProbes: 1, totalProbes: isComplete ? 1 : 2, isComplete: isComplete)
}

private let everything = snapshot([safe, group, review, trash, item("manual", .manual)])

@Suite("CleanSelection")
struct CleanSelectionTests {
    private func scanned(_ snapshot: ScanSnapshot = everything) -> CleanSelection {
        var selection = CleanSelection()
        selection.update(with: snapshot)
        return selection
    }

    private func selectedIDs(_ selection: CleanSelection, in snapshot: ScanSnapshot = everything) -> Set<String> {
        Set(selection.items(in: snapshot).map(\.id))
    }

    @Test("The first scan ticks Safe items only")
    func firstScan() {
        #expect(selectedIDs(scanned()) == ["safe", "group"])
        // Even if the Trash were ever reported as Safe.
        let safeTrash = snapshot([safe, item(ScanItem.trashItemID, .safe)])
        #expect(selectedIDs(scanned(safeTrash), in: safeTrash) == ["safe"])
    }

    @Test("Safe only and Add Review alternate and never tick the Trash")
    func presetsWithoutTrash() {
        var selection = scanned()
        #expect(selection.offeredPreset(in: everything) == .addReview)
        selection.apply(.addReview, to: everything)
        #expect(selectedIDs(selection) == ["safe", "group", "review"])
        #expect(selection.offeredPreset(in: everything) == .safeOnly)
        selection.apply(.safeOnly, to: everything)
        #expect(selectedIDs(selection) == ["safe", "group"])
        #expect(selection.offeredPreset(in: everything) == .addReview)
    }

    @Test("Safe only unticks a Trash ticked by hand, Add Review leaves it as it is")
    func presetsWithTrash() {
        var selection = scanned()
        selection.toggle(trash)
        #expect(selection.offeredPreset(in: everything) == .safeOnly)
        var added = selection
        added.apply(.addReview, to: everything)
        #expect(selectedIDs(added) == ["safe", "group", "review", ScanItem.trashItemID])
        selection.apply(.safeOnly, to: everything)
        #expect(selectedIDs(selection) == ["safe", "group"])
    }

    @Test("No preset is offered that would do nothing")
    func pointlessPreset() {
        let onlyTrash = snapshot([safe, trash])
        #expect(scanned(onlyTrash).offeredPreset(in: onlyTrash) == nil)
        #expect(scanned(snapshot([safe])).offeredPreset(in: snapshot([safe])) == nil)
    }

    @Test("Select All in Review skips the Trash and still turns into Deselect All, which clears it")
    func selectAll() {
        var selection = scanned()
        selection.toggleAll(in: .review, of: everything)
        #expect(selectedIDs(selection) == ["safe", "group", "review"])
        #expect(selection.isAllSelected(in: .review, of: everything))
        selection.toggle(trash)
        #expect(selection.isAllSelected(in: .review, of: everything))
        selection.toggleAll(in: .review, of: everything)
        #expect(selectedIDs(selection) == ["safe", "group"])
    }

    @Test("With only the Trash in Review, Select All is unavailable until it was ticked by hand")
    func selectAllWithOnlyTrash() {
        let onlyTrash = snapshot([safe, trash])
        var selection = scanned(onlyTrash)
        #expect(!selection.canToggleAll(in: .review, of: onlyTrash))
        selection.toggleAll(in: .review, of: onlyTrash)
        #expect(selectedIDs(selection, in: onlyTrash) == ["safe"])
        selection.toggle(trash)
        #expect(selection.canToggleAll(in: .review, of: onlyTrash))
        selection.toggleAll(in: .review, of: onlyTrash)
        #expect(selectedIDs(selection, in: onlyTrash) == ["safe"])
    }

    @Test("A first scan that is cancelled ticks Safe items again next time")
    func cancelledFirstScan() {
        var selection = CleanSelection()
        selection.update(with: snapshot([safe], isComplete: false))
        #expect(!selection.isInitialized)
        selection.update(with: everything)
        #expect(selectedIDs(selection) == ["safe", "group"])
    }

    @Test("Once the user has chosen or confirmed, no scan ticks anything new")
    func nothingBehindTheUsersBack() {
        var toggled = CleanSelection()
        toggled.update(with: snapshot([safe], isComplete: false))
        toggled.toggle(review)
        toggled.update(with: everything)
        #expect(selectedIDs(toggled) == ["safe", "review"])

        var confirmed = CleanSelection()
        let partial = snapshot([safe], isComplete: false)
        confirmed.update(with: partial)
        confirmed.didConfirm(CleanPlan(items: confirmed.items(in: partial), trashReviewItems: true))
        confirmed.update(with: everything)
        #expect(selectedIDs(confirmed) == ["safe"])
    }

    @Test("Confirming a clean unticks the Trash, which that clean may fill again")
    func confirmUnticksTrash() {
        var selection = scanned()
        selection.toggle(trash)
        selection.didConfirm(CleanPlan(items: selection.items(in: everything), trashReviewItems: true))
        selection.update(with: everything)
        #expect(selectedIDs(selection) == ["safe", "group"])
    }

    @Test("Confirming a clean unticks a Trash hidden by an in-use conflict")
    func confirmUnticksHiddenTrash() {
        var selection = scanned()
        selection.toggle(trash)
        let plan = CleanPlan(
            items: selection.items(in: everything),
            trashReviewItems: true,
            conflicts: [RunningAppConflict(
                itemID: ScanItem.trashItemID,
                matchedBundleID: "com.example.process",
                displayName: "Example process"
            )]
        )

        #expect(plan.items.map(\.id) == ["safe", "group"])
        selection.didConfirm(plan)
        #expect(!selection.itemIDs.contains(ScanItem.trashItemID))
    }

    @Test("Only a complete scan drops items that are gone")
    func pruning() {
        var selection = scanned()
        selection.update(with: snapshot([group], isComplete: false))
        #expect(selection.itemIDs == ["safe"])
        selection.update(with: snapshot([group]))
        #expect(selection.itemIDs.isEmpty)
        #expect(selection.childIDs == ["a", "b"])
    }

    @Test("A partly ticked item is cut down to its ticked children")
    func partial() throws {
        var selection = scanned()
        selection.toggle(group.children[0])
        #expect(selection.state(of: group) == .partial)
        let picked = try #require(selection.items(in: everything).first { $0.id == "group" })
        #expect(picked.targetPaths == ["/b"])
        #expect(picked.children.map(\.id) == ["b"])
        #expect(picked.bytes == 20)
    }
}

@Suite("CleanPlan")
struct CleanPlanTests {
    private let admin = item("admin", .review, 1_000, requiresAdmin: true)
    private let project = item("project", .review, 10, alwaysMovesToTrash: true)

    private func conflict(_ itemID: String, childID: String? = nil) -> RunningAppConflict {
        RunningAppConflict(
            itemID: itemID,
            childID: childID,
            matchedBundleID: "com.example.open",
            displayName: "Example"
        )
    }

    @Test("Hides a leaf target owned by an open app")
    func hidesOpenLeaf() {
        let plan = CleanPlan(items: [safe, review], trashReviewItems: true, conflicts: [conflict("safe")])

        #expect(plan.items.map(\.id) == ["review"])
        #expect(plan.targetCount == 1)
    }

    @Test("Keeps non-conflicted children in a grouped target")
    func keepsClosedChildren() throws {
        let plan = CleanPlan(
            items: [group],
            trashReviewItems: true,
            conflicts: [conflict("group", childID: "a")]
        )

        let visible = try #require(plan.items.first)
        #expect(visible.id == group.id)
        #expect(visible.children.map(\.id) == ["b"])
        #expect(visible.targetPaths == ["/b"])
        #expect(visible.bytes == 20)
    }

    @Test("Removes a grouped target when every child is in use")
    func hidesOpenGroup() {
        let plan = CleanPlan(
            items: [group],
            trashReviewItems: true,
            conflicts: [conflict("group", childID: "a"), conflict("group", childID: "b")]
        )

        #expect(plan.items.isEmpty)
        #expect(plan.targetCount == 0)
    }

    @Test("Leaves a plan unchanged when no app is in use")
    func leavesPlanWithoutConflicts() {
        let plan = CleanPlan(items: [safe, group], trashReviewItems: true)

        #expect(plan.items == [safe, group])
        #expect(plan.totalBytes == safe.bytes + group.bytes)
    }

    @Test("Splits what goes to the Trash from what is deleted for good")
    func split() {
        let plan = CleanPlan(items: [safe, review, trash, admin, project], trashReviewItems: true)
        #expect(plan.bytesToTrash == 110)
        #expect(plan.bytesDeletedForGood == 1_600)
        #expect(plan.emptiesTrash)
        #expect(plan.requiresAdmin)
        #expect(plan.options.trashReviewItems)

        let off = CleanPlan(items: [safe, review, project], trashReviewItems: false)
        #expect(off.bytesToTrash == 10)
        #expect(!off.emptiesTrash)
        #expect(!off.options.trashReviewItems)
    }

    @Test("Outlook of a group of items")
    func outlook() {
        #expect([review, project].removalOutlook(trashReviewItems: true) == .allToTrash)
        #expect([review, project].removalOutlook(trashReviewItems: false) == .mixed)
        #expect([trash, admin].removalOutlook(trashReviewItems: true) == .allForGood)
        #expect([review, trash].removalOutlook(trashReviewItems: true) == .mixed)
    }

    @Test("The engine for a clean allows only the selected folders")
    func allowedTargets() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("sweepit-plan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let environment = ProbeEnvironment(
            homeDirectory: base.path, systemRoot: base.path + "/system", localSnapshotLister: { [] }
        )
        // `Work` is not a built-in project folder.
        let picked = environment.homePath("Work/site/node_modules")
        let other = environment.homePath("Work/shop/node_modules")
        for path in [picked, other] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        let engine = ReclaimEngine(
            environment: environment, operationLog: nil, trashHandler: { _ in nil }, adminRemover: { _ in .cancelled }
        )
        let selected = item(ProjectArtifactsProbe.itemID, .review, children: [
            ScanChildItem(id: "p", title: "p", path: picked, bytes: 1)
        ], alwaysMovesToTrash: true)

        let scoped = engine.allowingTargets(of: [selected], projectFolders: [environment.homePath("Work")])
        #expect(throws: Never.self) { try scoped.pathValidator.validate(picked) }
        #expect(throws: PathValidationError.self) { try scoped.pathValidator.validate(other) }
        let unscoped = engine.allowingTargets(of: [selected], projectFolders: [])
        #expect(throws: PathValidationError.self) { try unscoped.pathValidator.validate(picked) }
    }
}

@Suite("ReclaimTargetCounts")
struct ReclaimTargetCountsTests {
    private func outcome(_ id: String, _ disposition: ReclaimDisposition, reason: String? = nil) -> ReclaimTargetOutcome {
        ReclaimTargetOutcome(
            itemID: id, itemTitle: id, path: "/\(id)", risk: .safe, disposition: disposition, bytesFreed: 1, reason: reason
        )
    }

    private func run(_ outcomes: [ReclaimTargetOutcome]) -> ReclaimRunSummary {
        ReclaimRunSummary(startedAt: Date(), finishedAt: Date(), outcomes: outcomes)
    }

    @Test("A target with several outcomes counts once, as partly removed")
    func partly() {
        let summary = run([
            outcome("clean", .deleted), outcome("trashed", .trashed),
            outcome("locked", .deleted), outcome("locked", .failed, reason: "1 item could not be removed"),
            outcome("stopped", .trashed), outcome("stopped", .skipped, reason: "Cancelled"),
            outcome("broken", .failed), outcome("open", .skipped, reason: "Skipped because it is running"),
            outcome("later", .skipped, reason: "Cancelled")
        ])
        #expect(summary.targetCounts == ReclaimTargetCounts(
            deleted: 1, trashed: 1, partly: 2, skipped: 1, failed: 1, notCleaned: 1
        ))
        #expect(summary.wasStopped)
        #expect(summary.partlyRemovedTargetKeys == [
            outcome("locked", .deleted).targetKey, outcome("stopped", .trashed).targetKey
        ])
    }

    @Test("Items the engine leaves after Stop are recognised")
    func stoppedByEngine() async {
        let home = NSTemporaryDirectory() + "sweepit-stop-\(UUID().uuidString)"
        let engine = ReclaimEngine(
            environment: ProbeEnvironment(homeDirectory: home, systemRoot: home + "/system", localSnapshotLister: { [] }),
            operationLog: nil, trashHandler: { _ in nil }, adminRemover: { _ in .cancelled }
        )
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await engine.reclaim(items: [safe])
        }
        let summary = await task.value
        #expect(summary.wasStopped)
        #expect(summary.targetCounts == ReclaimTargetCounts(notCleaned: 1))
    }
}
