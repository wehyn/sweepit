import Foundation

/// Free and used bytes of the scanned volume at the end of one complete Clean scan.
public struct HistoryVolumeSample: Codable, Equatable, Sendable {
    public let date: Date
    public let freeBytes: Int64
    public let usedBytes: Int64

    public init(date: Date, freeBytes: Int64, usedBytes: Int64) {
        self.date = date
        self.freeBytes = max(0, freeBytes)
        self.usedBytes = max(0, usedBytes)
    }

    private enum CodingKeys: String, CodingKey {
        case date = "t"
        case freeBytes = "f"
        case usedBytes = "u"
    }
}

/// Size of one `ScanItem` (by id) at the end of one complete Clean scan.
public struct HistoryItemSample: Codable, Equatable, Sendable {
    public let date: Date
    public let bytes: Int64

    public init(date: Date, bytes: Int64) {
        self.date = date
        self.bytes = max(0, bytes)
    }

    private enum CodingKeys: String, CodingKey {
        case date = "t"
        case bytes = "b"
    }
}

/// Local storage history. Pure value type: every mutation returns a new, pruned copy.
///
/// Bounds: samples older than `retention` are dropped, at most one sample per hour is kept for the
/// volume and for each item (a later scan in the same hour replaces the earlier one), and the
/// number of tracked item ids is capped.
public struct HistoryData: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let defaultRetention: TimeInterval = 90 * 86_400
    public static let maxTrackedItems = 128

    public var version: Int
    /// Volume samples, oldest first.
    public var volume: [HistoryVolumeSample]
    /// Item samples keyed by `ScanItem.id`, oldest first.
    public var items: [String: [HistoryItemSample]]

    public init(
        version: Int = HistoryData.currentVersion,
        volume: [HistoryVolumeSample] = [],
        items: [String: [HistoryItemSample]] = [:]
    ) {
        self.version = version
        self.volume = volume
        self.items = items
    }

    public static let empty = HistoryData()

    public var isEmpty: Bool {
        volume.isEmpty && items.isEmpty
    }

    /// Records one complete scan, then prunes relative to `now`.
    public func recording(
        scanAt date: Date,
        freeBytes: Int64,
        usedBytes: Int64,
        itemBytes: [String: Int64],
        now: Date,
        retention: TimeInterval = HistoryData.defaultRetention
    ) -> HistoryData {
        var copy = self
        copy.volume = Self.upsert(
            HistoryVolumeSample(date: date, freeBytes: freeBytes, usedBytes: usedBytes),
            into: copy.volume,
            date: \.date
        )
        for (id, bytes) in itemBytes where !id.isEmpty {
            copy.items[id] = Self.upsert(
                HistoryItemSample(date: date, bytes: bytes),
                into: copy.items[id] ?? [],
                date: \.date
            )
        }
        return copy.pruned(now: now, retention: retention)
    }

    /// Drops samples outside `[now - retention, now + 1h]`, enforces one sample per hour,
    /// removes item ids with no remaining samples and caps the tracked id count.
    public func pruned(now: Date, retention: TimeInterval = HistoryData.defaultRetention) -> HistoryData {
        let oldest = now.addingTimeInterval(-retention)
        let newest = now.addingTimeInterval(3_600)
        func keep(_ date: Date) -> Bool { date >= oldest && date <= newest }

        var copy = self
        copy.version = Self.currentVersion
        copy.volume = Self.onePerHour(volume.filter { keep($0.date) }, date: \.date)

        var items: [String: [HistoryItemSample]] = [:]
        for (id, samples) in self.items {
            let kept = Self.onePerHour(samples.filter { keep($0.date) }, date: \.date)
            if !kept.isEmpty { items[id] = kept }
        }
        if items.count > Self.maxTrackedItems {
            // Keep the ids seen most recently.
            let ranked = items.sorted { ($0.value.last?.date ?? .distantPast) > ($1.value.last?.date ?? .distantPast) }
            items = Dictionary(uniqueKeysWithValues: ranked.prefix(Self.maxTrackedItems).map { ($0.key, $0.value) })
        }
        copy.items = items
        return copy
    }

    /// Index of the clock hour containing `date`; two samples in the same bucket collapse to one.
    public static func hourBucket(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 / 3_600).rounded(.down))
    }

    /// Start of the clock hour containing `date`.
    public static func hourStart(_ date: Date) -> Date {
        Date(timeIntervalSince1970: TimeInterval(hourBucket(date)) * 3_600)
    }

    private static func upsert<T>(_ sample: T, into samples: [T], date: KeyPath<T, Date>) -> [T] {
        let bucket = hourBucket(sample[keyPath: date])
        var result = samples.filter { hourBucket($0[keyPath: date]) != bucket }
        result.append(sample)
        result.sort { $0[keyPath: date] < $1[keyPath: date] }
        return result
    }

    /// Sorts by date and keeps the latest sample of each hour.
    private static func onePerHour<T>(_ samples: [T], date: KeyPath<T, Date>) -> [T] {
        let sorted = samples.sorted { $0[keyPath: date] < $1[keyPath: date] }
        var result: [T] = []
        result.reserveCapacity(sorted.count)
        for sample in sorted {
            if let last = result.last, hourBucket(last[keyPath: date]) == hourBucket(sample[keyPath: date]) {
                result[result.count - 1] = sample
            } else {
                result.append(sample)
            }
        }
        return result
    }
}
