import Foundation
import Testing
@testable import SweepitCore

@Suite("VolumeSummary")
struct VolumeSummaryTests {
    @Test("Computes used bytes, fraction, and percent accurately")
    func computesCapacityMath() {
        let vol = VolumeSummary(
            name: "Macintosh HD",
            mountPath: "/",
            totalBytes: 500_000_000_000,
            availableBytes: 125_000_000_000
        )

        #expect(vol.usedBytes == 375_000_000_000)
        #expect(vol.usedFraction == 0.75)
        #expect(vol.usedPercent == 75)
    }

    @Test("Clamps out-of-range capacities safely")
    func clampsInvalidValues() {
        let negative = VolumeSummary(name: "Disk", mountPath: "/", totalBytes: -10, availableBytes: -5)
        #expect(negative.totalBytes == 0)
        #expect(negative.availableBytes == 0)
        #expect(negative.usedBytes == 0)
        #expect(negative.usedFraction == 0)

        let overAvailable = VolumeSummary(name: "Disk", mountPath: "/", totalBytes: 100, availableBytes: 250)
        #expect(overAvailable.availableBytes == 100)
        #expect(overAvailable.usedBytes == 0)
        #expect(overAvailable.usedFraction == 0)
    }

    @Test("Reads current root volume on macOS")
    func readsRootVolume() {
        let root = VolumeSummary.current(at: "/")
        #expect(root != nil)
        if let root {
            #expect(root.totalBytes > 0)
            #expect(root.availableBytes <= root.totalBytes)
            #expect(root.usedFraction >= 0 && root.usedFraction <= 1)
        }
    }

    @Test("Formats compact menu bar byte labels")
    func formatsCompactLabels() {
        #expect(ByteFormatting.compactMenuBar(from: 113_200_000_000) == "113 GB")
        #expect(ByteFormatting.compactMenuBar(from: 4_300_000_000) == "4.3 GB")
        #expect(ByteFormatting.compactMenuBar(from: 1_250_000_000_000) == "1.2 TB" || ByteFormatting.compactMenuBar(from: 1_250_000_000_000) == "1.3 TB")
        #expect(ByteFormatting.compactMenuBar(from: 450_000_000) == "450 MB")
    }
}

@Suite("RiskTier")
struct RiskTierTests {
    @Test("Sorts safe before review before manual")
    func sortsInExpectedOrder() {
        let unsorted: [RiskTier] = [.manual, .safe, .review]
        #expect(unsorted.sorted() == [.safe, .review, .manual])
    }
}

@Suite("MenuBarMetric")
struct MenuBarMetricTests {
    @Test("Includes the RAM display choices with stable titles")
    func titles() {
        #expect(MenuBarMetric.allCases.map(\.title) == [
            "Free space", "Selected to clean", "CPU load", "RAM used", "RAM used, CPU load"
        ])
        #expect(MenuBarMetric.memoryUsed.rawValue == "memoryUsed")
        #expect(MenuBarMetric.memoryAndCPU.rawValue == "memoryAndCPU")
    }

    @Test("Round trips the new settings values")
    func codableRoundTrip() throws {
        let data = try JSONEncoder().encode(MenuBarMetric.memoryAndCPU)
        #expect(try JSONDecoder().decode(MenuBarMetric.self, from: data) == .memoryAndCPU)
    }
}

@Suite("AppSettingsStore")
struct AppSettingsStoreTests {
    @Test("Uses sensible defaults and persists changes in an isolated suite")
    func persistsSettings() {
        let suiteName = "com.sweepit.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AppSettingsStore(defaults: defaults)
        #expect(store.menuBarMetric == .freeSpace)
        #expect(store.trashReviewItems == true)
        #expect(store.dismissedFDABanner == false)

        store.menuBarMetric = .cpuLoad
        store.trashReviewItems = false
        store.dismissedFDABanner = true

        let reloaded = AppSettingsStore(defaults: defaults)
        #expect(reloaded.menuBarMetric == .cpuLoad)
        #expect(reloaded.trashReviewItems == false)
        #expect(reloaded.dismissedFDABanner == true)
    }
}

@Suite("FullDiskAccessChecker")
struct FullDiskAccessCheckerTests {
    @Test("Returns granted when a probe directory is readable")
    func returnsGrantedForReadableTempDirectory() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sweepit-fda-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let checker = FullDiskAccessChecker(probePaths: [tempDir.path])
        #expect(checker.check() == .granted)
    }

    @Test("Returns unknown when no probe paths exist")
    func returnsUnknownWhenMissing() {
        let missing = "/nonexistent/sweepit-probe-\(UUID().uuidString)"
        let checker = FullDiskAccessChecker(probePaths: [missing])
        #expect(checker.check() == .unknown)
    }

    @Test("Returns denied when a probe directory rejects read permissions")
    func returnsDeniedForUnreadableTempDirectory() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sweepit-fda-denied-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: tempDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempDir.path)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let checker = FullDiskAccessChecker(probePaths: [tempDir.path])
        #expect(checker.check() == .denied)
    }
}
