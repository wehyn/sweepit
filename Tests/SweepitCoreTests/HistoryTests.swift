import Foundation
import Testing
@testable import SweepitCore

private let gb: Int64 = 1_000_000_000
private let hour: TimeInterval = 3_600
private let day: TimeInterval = 86_400

private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

/// Thursday 2026-12-17 12:00 UTC.
private let referenceNow = Date(timeIntervalSince1970: 1_797_508_800)

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sweepit-history-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func run(
    finishedAt: Date,
    outcomes: [(itemID: String, freed: Int64, disposition: ReclaimDisposition)]
) -> ReclaimRunSummary {
    ReclaimRunSummary(
        startedAt: finishedAt.addingTimeInterval(-5),
        finishedAt: finishedAt,
        outcomes: outcomes.map {
            ReclaimTargetOutcome(
                itemID: $0.itemID,
                itemTitle: $0.itemID,
                path: "/tmp/\($0.itemID)",
                risk: .safe,
                disposition: $0.disposition,
                bytesFreed: $0.freed
            )
        }
    )
}

private func leafItem(_ id: String, bytes: Int64, risk: RiskTier = .safe) -> ScanItem {
    ScanItem(
        id: id,
        title: id,
        subtitle: "",
        risk: risk,
        category: .caches,
        bytes: bytes,
        itemCount: 1,
        targetPaths: ["/tmp/\(id)"],
        iconHint: .cache
    )
}

@Suite("HistoryData")
struct HistoryDataTests {
    @Test("Keeps at most one sample per hour per item and for the volume; the later scan wins")
    func onePerHourCap() {
        let base = Date(timeIntervalSince1970: TimeInterval(HistoryData.hourBucket(referenceNow)) * hour)
        var history = HistoryData.empty
        history = history.recording(scanAt: base.addingTimeInterval(60), freeBytes: 100 * gb, usedBytes: 400 * gb,
                                    itemBytes: ["npm-cache": 1 * gb], now: referenceNow)
        history = history.recording(scanAt: base.addingTimeInterval(1_800), freeBytes: 90 * gb, usedBytes: 410 * gb,
                                    itemBytes: ["npm-cache": 2 * gb], now: referenceNow)
        #expect(history.volume.count == 1)
        #expect(history.volume.first?.freeBytes == 90 * gb)
        #expect(history.items["npm-cache"]?.count == 1)
        #expect(history.items["npm-cache"]?.first?.bytes == 2 * gb)

        history = history.recording(scanAt: base.addingTimeInterval(hour + 10), freeBytes: 80 * gb, usedBytes: 420 * gb,
                                    itemBytes: ["npm-cache": 3 * gb], now: referenceNow.addingTimeInterval(hour))
        #expect(history.volume.map(\.freeBytes) == [90 * gb, 80 * gb])
        #expect(history.items["npm-cache"]?.map(\.bytes) == [2 * gb, 3 * gb])
    }

    @Test("Prunes samples older than 90 days and drops items with nothing left")
    func pruning() {
        let old = referenceNow.addingTimeInterval(-91 * day)
        let recent = referenceNow.addingTimeInterval(-89 * day)
        let history = HistoryData(
            volume: [
                HistoryVolumeSample(date: old, freeBytes: 1, usedBytes: 1),
                HistoryVolumeSample(date: recent, freeBytes: 2, usedBytes: 2)
            ],
            items: [
                "gone": [HistoryItemSample(date: old, bytes: 5)],
                "kept": [HistoryItemSample(date: old, bytes: 5), HistoryItemSample(date: recent, bytes: 6)]
            ]
        )
        let pruned = history.pruned(now: referenceNow)
        #expect(pruned.volume.map(\.freeBytes) == [2])
        #expect(pruned.items["gone"] == nil)
        #expect(pruned.items["kept"]?.map(\.bytes) == [6])

        // Recording prunes on write too.
        let recorded = history.recording(scanAt: referenceNow, freeBytes: 3, usedBytes: 3, itemBytes: [:], now: referenceNow)
        #expect(recorded.volume.map(\.freeBytes) == [2, 3])
        #expect(recorded.items["gone"] == nil)
    }

    @Test("Collapses duplicate hours found in a loaded file")
    func collapsesDuplicateHoursOnPrune() {
        let base = HistoryData.hourStart(referenceNow)
        let history = HistoryData(volume: [
            HistoryVolumeSample(date: base.addingTimeInterval(50), freeBytes: 2, usedBytes: 0),
            HistoryVolumeSample(date: base.addingTimeInterval(10), freeBytes: 1, usedBytes: 0)
        ])
        #expect(history.pruned(now: referenceNow).volume.map(\.freeBytes) == [2])
    }
}

@Suite("HistoryStore")
struct HistoryStoreTests {
    @Test("Missing file loads as empty history")
    func missingFile() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(fileURL: dir.appendingPathComponent("history.json"))
        #expect(await store.load(now: referenceNow) == .empty)
    }

    @Test("Corrupt or wrong-version files load as empty and are replaced on the next write")
    func corruptRecovery() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        for garbage in ["{not json", "[]", "{\"version\":99,\"volume\":[],\"items\":{}}", ""] {
            let url = dir.appendingPathComponent("history-\(UUID().uuidString).json")
            try Data(garbage.utf8).write(to: url)
            let store = HistoryStore(fileURL: url)
            #expect(await store.load(now: referenceNow) == .empty)

            let recorded = await store.record(scanAt: referenceNow, freeBytes: 5 * gb, usedBytes: 1 * gb,
                                              itemBytes: ["trash": gb], now: referenceNow)
            #expect(recorded.volume.count == 1)
            let reloaded = HistoryStore(fileURL: url)
            #expect(await reloaded.load(now: referenceNow).volume.first?.freeBytes == 5 * gb)
        }
    }

    @Test("A directory in place of the file never crashes")
    func directoryInsteadOfFile() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.json")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let store = HistoryStore(fileURL: url)
        #expect(await store.load(now: referenceNow) == .empty)
        let recorded = await store.record(scanAt: referenceNow, freeBytes: 1, usedBytes: 1, itemBytes: [:], now: referenceNow)
        #expect(recorded.volume.count == 1)
    }

    @Test("Round-trips to disk and Forget deletes the file")
    func roundTripAndForget() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("nested/history.json")
        let store = HistoryStore(fileURL: url)
        await store.record(scanAt: referenceNow.addingTimeInterval(-2 * day), freeBytes: 7 * gb, usedBytes: 3 * gb,
                           itemBytes: ["npm-cache": 2 * gb], now: referenceNow)
        #expect(FileManager.default.fileExists(atPath: url.path))

        let reloaded = await HistoryStore(fileURL: url).load(now: referenceNow)
        #expect(reloaded.volume.first?.freeBytes == 7 * gb)
        #expect(reloaded.items["npm-cache"]?.first?.bytes == 2 * gb)

        try await store.forget()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(await store.load(now: referenceNow) == .empty)
    }
}

@Suite("FreeSpaceTrend")
struct FreeSpaceTrendTests {
    private func build(_ samples: [HistoryVolumeSample], runs: [ReclaimRunSummary] = []) -> FreeSpaceTrend {
        FreeSpaceTrend.build(samples: samples, cleanRuns: runs, now: referenceNow,
                             calendar: utcCalendar(), locale: Locale(identifier: "en_US_POSIX"))
    }

    @Test("Zero or one sample, or only today's samples, reads 'History starts today'")
    func historyStartsToday() {
        #expect(build([]).summary == "History starts today")
        #expect(!build([]).canDrawLine)

        let one = build([HistoryVolumeSample(date: referenceNow.addingTimeInterval(-3 * day), freeBytes: gb, usedBytes: 0)])
        #expect(one.summary == "History starts today")
        #expect(!one.canDrawLine)

        let today = build([
            HistoryVolumeSample(date: referenceNow.addingTimeInterval(-2 * hour), freeBytes: 50 * gb, usedBytes: 0),
            HistoryVolumeSample(date: referenceNow, freeBytes: 40 * gb, usedBytes: 0)
        ])
        #expect(today.summary == "History starts today")
        #expect(today.canDrawLine)
        #expect(today.deltaBytes == nil)
    }

    @Test("Summarises the change since the earliest sample of the past six days, by weekday")
    func downSinceWeekday() {
        let trend = build([
            HistoryVolumeSample(date: referenceNow.addingTimeInterval(-20 * day), freeBytes: 90 * gb, usedBytes: 0),
            // Monday 2026-12-14.
            HistoryVolumeSample(date: referenceNow.addingTimeInterval(-3 * day), freeBytes: 60 * gb, usedBytes: 0),
            HistoryVolumeSample(date: referenceNow.addingTimeInterval(-1 * day), freeBytes: 55 * gb, usedBytes: 0),
            HistoryVolumeSample(date: referenceNow, freeBytes: 48 * gb, usedBytes: 0)
        ])
        #expect(trend.summary == "Down 12 GB since Monday")
        #expect(trend.deltaBytes == -12 * gb)
        #expect(trend.points.count == 4)
    }

    @Test("Ignores samples outside the 30-day window and reports gains")
    func windowAndUp() {
        let trend = build([
            HistoryVolumeSample(date: referenceNow.addingTimeInterval(-45 * day), freeBytes: 10 * gb, usedBytes: 0),
            HistoryVolumeSample(date: referenceNow.addingTimeInterval(-2 * day), freeBytes: 30 * gb, usedBytes: 0),
            HistoryVolumeSample(date: referenceNow, freeBytes: 35 * gb, usedBytes: 0)
        ])
        #expect(trend.points.count == 2)
        #expect(trend.summary == "Up 5 GB since Tuesday")
    }

    @Test("Places clean runs on the line, interpolated, with 'Cleaned N GB' labels")
    func cleanMarkers() {
        let start = referenceNow.addingTimeInterval(-4 * day)
        let trend = build(
            [
                HistoryVolumeSample(date: start, freeBytes: 40 * gb, usedBytes: 0),
                HistoryVolumeSample(date: start.addingTimeInterval(2 * day), freeBytes: 60 * gb, usedBytes: 0),
                HistoryVolumeSample(date: referenceNow, freeBytes: 58 * gb, usedBytes: 0)
            ],
            runs: [
                run(finishedAt: start.addingTimeInterval(day), outcomes: [("npm-cache", 11_500_000_000, .deleted)]),
                run(finishedAt: start.addingTimeInterval(-day), outcomes: [("npm-cache", gb, .deleted)]),
                run(finishedAt: start.addingTimeInterval(day + hour), outcomes: [("npm-cache", 0, .skipped)])
            ]
        )
        #expect(trend.markers.count == 1)
        #expect(trend.markers.first?.freeBytes == 50 * gb)
        #expect(trend.markers.first?.label == "Cleaned 11.5 GB")
    }

    @Test("Moving to the Trash and emptying it later is marked once, when the space came back")
    func trashMovesHaveNoMarker() {
        let start = referenceNow.addingTimeInterval(-4 * day)
        let trend = build(
            [
                HistoryVolumeSample(date: start, freeBytes: 40 * gb, usedBytes: 0),
                HistoryVolumeSample(date: referenceNow, freeBytes: 45 * gb, usedBytes: 0)
            ],
            runs: [
                run(finishedAt: start.addingTimeInterval(day), outcomes: [("ios-backups", 5 * gb, .trashed)]),
                run(finishedAt: start.addingTimeInterval(2 * day), outcomes: [
                    ("user-trash", 5 * gb, .deleted), ("downloads-installers", 3 * gb, .trashed)
                ])
            ]
        )
        #expect(trend.markers.map(\.bytesFreed) == [5 * gb])
    }
}

@Suite("ItemInsights")
struct ItemInsightsTests {
    private func history(_ id: String, sizes: [(daysAgo: Double, bytes: Int64)]) -> HistoryData {
        HistoryData(items: [id: sizes.map {
            HistoryItemSample(date: referenceNow.addingTimeInterval(-$0.daysAgo * day), bytes: $0.bytes)
        }])
    }

    @Test("Growth needs both +50% and +1 GB over the median of at least two earlier scans")
    func growthThresholds() {
        // +1.5 GB and +75%.
        #expect(ItemInsights.notableGrowth(current: 3_500_000_000, priorSizes: [2 * gb, 2 * gb, 9 * gb]) == 1_500_000_000)
        // +1 GB exactly and +50% exactly.
        #expect(ItemInsights.notableGrowth(current: 3 * gb, priorSizes: [2 * gb, 2 * gb]) == gb)
        // +2 GB but only +20%.
        #expect(ItemInsights.notableGrowth(current: 12 * gb, priorSizes: [10 * gb, 10 * gb]) == nil)
        // +100% but only +0.4 GB.
        #expect(ItemInsights.notableGrowth(current: 800_000_000, priorSizes: [400_000_000, 400_000_000]) == nil)
        // One earlier scan is not enough.
        #expect(ItemInsights.notableGrowth(current: 10 * gb, priorSizes: [gb]) == nil)
    }

    @Test("Uses this week's earlier scans only, never the current hour")
    func priorWindow() {
        let data = history("npm-cache", sizes: [(10, 1), (3, 2), (1, 3), (0, 4)])
        #expect(ItemInsights.priorSizes(for: "npm-cache", history: data, scannedAt: referenceNow) == [2, 3])
    }

    @Test("Notes a grown row and leaves fine rows without a note")
    func notesForRows() {
        var data = history("npm-cache", sizes: [(4, 2 * gb), (2, 2 * gb)])
        data.items["trash"] = [
            HistoryItemSample(date: referenceNow.addingTimeInterval(-4 * day), bytes: 5 * gb),
            HistoryItemSample(date: referenceNow.addingTimeInterval(-2 * day), bytes: 5 * gb)
        ]
        let notes = ItemInsights.notes(
            items: [leafItem("npm-cache", bytes: 4 * gb), leafItem("trash", bytes: 5 * gb)],
            history: data,
            cleanRuns: [],
            scannedAt: referenceNow
        )
        #expect(notes["npm-cache"] == .grew(bytes: 2 * gb))
        #expect(notes["trash"] == nil)
    }

    @Test("Back after cleaning: cleaned, then grew back to at least half and 500 MB")
    func backAfterCleaning() {
        let cleanedAt = referenceNow.addingTimeInterval(-5 * day)
        let runs = [run(finishedAt: cleanedAt, outcomes: [("xcode-derived-data", 6 * gb, .deleted)])]

        #expect(ItemInsights.backAfterCleaning(item: leafItem("xcode-derived-data", bytes: 3 * gb),
                                               cleanRuns: runs, scannedAt: referenceNow) == cleanedAt)
        // Under half of what was freed.
        #expect(ItemInsights.backAfterCleaning(item: leafItem("xcode-derived-data", bytes: 2 * gb),
                                               cleanRuns: runs, scannedAt: referenceNow) == nil)
        // Small items never count as back.
        let small = [run(finishedAt: cleanedAt, outcomes: [("npm-cache", 400_000_000, .deleted)])]
        #expect(ItemInsights.backAfterCleaning(item: leafItem("npm-cache", bytes: 400_000_000),
                                               cleanRuns: small, scannedAt: referenceNow) == nil)
        // Skipped or failed outcomes are not cleans.
        let skipped = [run(finishedAt: cleanedAt, outcomes: [("xcode-derived-data", 0, .skipped)])]
        #expect(ItemInsights.backAfterCleaning(item: leafItem("xcode-derived-data", bytes: 6 * gb),
                                               cleanRuns: skipped, scannedAt: referenceNow) == nil)
        // A clean after this scan, or older than 30 days, is ignored.
        let later = [run(finishedAt: referenceNow.addingTimeInterval(hour), outcomes: [("xcode-derived-data", 6 * gb, .deleted)])]
        #expect(ItemInsights.backAfterCleaning(item: leafItem("xcode-derived-data", bytes: 6 * gb),
                                               cleanRuns: later, scannedAt: referenceNow) == nil)
        let old = [run(finishedAt: referenceNow.addingTimeInterval(-31 * day), outcomes: [("xcode-derived-data", 6 * gb, .deleted)])]
        #expect(ItemInsights.backAfterCleaning(item: leafItem("xcode-derived-data", bytes: 6 * gb),
                                               cleanRuns: old, scannedAt: referenceNow) == nil)
    }

    @Test("Grouped items compare only the children that were cleaned")
    func groupedBack() {
        let cleanedAt = referenceNow.addingTimeInterval(-2 * day)
        let cleanedChild = ScanChildItem(id: "other-user-caches::/c/a", title: "a", path: "/c/a", bytes: 300_000_000)
        let untouched = ScanChildItem(id: "other-user-caches::/c/b", title: "b", path: "/c/b", bytes: 9 * gb)
        let item = ScanItem(id: "other-user-caches", title: "Other", subtitle: "", risk: .safe, category: .caches,
                            bytes: 9_300_000_000, itemCount: 2, targetPaths: ["/c/a", "/c/b"],
                            children: [cleanedChild, untouched], iconHint: .cache)
        let runs = [run(finishedAt: cleanedAt, outcomes: [("other-user-caches::/c/a", 2 * gb, .deleted)])]
        #expect(ItemInsights.backAfterCleaning(item: item, cleanRuns: runs, scannedAt: referenceNow) == nil)

        let regrown = ScanChildItem(id: "other-user-caches::/c/a", title: "a", path: "/c/a", bytes: 1_500_000_000)
        let item2 = ScanItem(id: "other-user-caches", title: "Other", subtitle: "", risk: .safe, category: .caches,
                             bytes: 10_500_000_000, itemCount: 2, targetPaths: ["/c/a", "/c/b"],
                             children: [regrown, untouched], iconHint: .cache)
        #expect(ItemInsights.backAfterCleaning(item: item2, cleanRuns: runs, scannedAt: referenceNow) == cleanedAt)
    }

    @Test("Back after cleaning takes precedence over growth")
    func precedence() {
        let cleanedAt = referenceNow.addingTimeInterval(-3 * day)
        let data = history("xcode-derived-data", sizes: [(5, 6 * gb), (2, 100_000_000), (1, 200_000_000)])
        let notes = ItemInsights.notes(
            items: [leafItem("xcode-derived-data", bytes: 5 * gb)],
            history: data,
            cleanRuns: [run(finishedAt: cleanedAt, outcomes: [("xcode-derived-data", 6 * gb, .trashed)])],
            scannedAt: referenceNow
        )
        #expect(notes["xcode-derived-data"] == .backAfterCleaning(cleanedAt: cleanedAt))
    }
}

@Suite("LowSpaceAlertState")
struct LowSpaceAlertTests {
    /// Feeds readings in order and returns which ones notified.
    private func feed(_ state: inout LowSpaceAlertState, _ readings: [Int64], _ threshold: LowSpaceThreshold) -> [Bool] {
        readings.map { state.evaluate(freeBytes: $0, threshold: threshold) }
    }

    @Test("Fires once on crossing below, then stays quiet until above threshold plus hysteresis")
    func hysteresis() {
        let threshold = LowSpaceThreshold.gb20
        #expect(threshold.hysteresisBytes == 2 * gb)
        var state = LowSpaceAlertState()

        let crossing = feed(&state, [25 * gb, 19 * gb, 15 * gb], threshold)
        #expect(crossing == [false, true, false])
        #expect(state.isLatched)

        // Back above the threshold but inside the hysteresis band: still quiet, still latched.
        let band = feed(&state, [21 * gb, 19 * gb, 22 * gb], threshold)
        #expect(band == [false, false, false])
        #expect(state.isLatched)

        // Clearly above re-arms without notifying; the next crossing fires again.
        let rearm = feed(&state, [22 * gb + 1], threshold)
        #expect(rearm == [false])
        #expect(!state.isLatched)
        let again = feed(&state, [18 * gb], threshold)
        #expect(again == [true])
    }

    @Test("Exactly at the threshold does not fire; a latched state restored from settings stays quiet")
    func boundaries() {
        var state = LowSpaceAlertState()
        let atThreshold = feed(&state, [10 * gb], .gb10)
        #expect(atThreshold == [false])

        var restored = LowSpaceAlertState(isLatched: true)
        let stillLow = feed(&restored, [5 * gb], .gb10)
        #expect(stillLow == [false])

        #expect(LowSpaceThreshold.gb10.hysteresisBytes == gb)
        #expect(LowSpaceThreshold.gb50.hysteresisBytes == 5 * gb)
    }
}
