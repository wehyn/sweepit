import Foundation

/// Outcome category for a single path processed by `ReclaimEngine`.
public enum ReclaimDisposition: String, Codable, Sendable, Equatable {
    case trashed
    case deleted
    case skipped
    case failed
}

/// Detailed outcome for one target path during a reclaim run.
public struct ReclaimTargetOutcome: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let itemID: String
    public let itemTitle: String
    public let path: String
    public let risk: RiskTier
    public let disposition: ReclaimDisposition
    public let bytesFreed: Int64
    public let reason: String?

    public init(
        id: UUID = UUID(),
        itemID: String,
        itemTitle: String,
        path: String,
        risk: RiskTier,
        disposition: ReclaimDisposition,
        bytesFreed: Int64,
        reason: String? = nil
    ) {
        self.id = id
        self.itemID = itemID
        self.itemTitle = itemTitle
        self.path = path
        self.risk = risk
        self.disposition = disposition
        self.bytesFreed = max(0, bytesFreed)
        self.reason = reason
    }
}

/// Persisted summary of one complete clean execution.
public struct ReclaimRunSummary: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let startedAt: Date
    public let finishedAt: Date
    /// Everything removed, including items still sitting in the Trash.
    public let totalBytesFreed: Int64
    public let deletedCount: Int
    public let trashedCount: Int
    public let skippedCount: Int
    public let failedCount: Int
    public let outcomes: [ReclaimTargetOutcome]

    public init(
        id: UUID = UUID(),
        startedAt: Date,
        finishedAt: Date,
        outcomes: [ReclaimTargetOutcome]
    ) {
        self.id = id
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.outcomes = outcomes
        self.totalBytesFreed = outcomes.reduce(0) { $0 + $1.bytesFreed }
        self.deletedCount = outcomes.count { $0.disposition == .deleted }
        self.trashedCount = outcomes.count { $0.disposition == .trashed }
        self.skippedCount = outcomes.count { $0.disposition == .skipped }
        self.failedCount = outcomes.count { $0.disposition == .failed }
    }

    public var durationSeconds: TimeInterval {
        max(0, finishedAt.timeIntervalSince(startedAt))
    }

    /// Moved to the Trash: this space comes back only once the Trash is emptied.
    public var bytesMovedToTrash: Int64 {
        outcomes.filter { $0.disposition == .trashed }.reduce(0) { $0 + $1.bytesFreed }
    }

    /// Space available again right after the run.
    public var bytesFreedNow: Int64 {
        max(0, totalBytesFreed - bytesMovedToTrash)
    }

    /// "Freed 2 GB · 1 GB in Trash", or `nil` when nothing was removed.
    public var freedSummary: String? {
        let freed = ByteFormatting.string(from: bytesFreedNow)
        let trashed = ByteFormatting.string(from: bytesMovedToTrash)
        return switch (bytesFreedNow > 0, bytesMovedToTrash > 0) {
        case (true, true): "Freed \(freed) · \(trashed) in Trash"
        case (true, false): "Freed \(freed)"
        case (false, true): "Moved \(trashed) to Trash"
        case (false, false): nil
        }
    }

    public var cleanedCount: Int {
        deletedCount + trashedCount
    }
}

/// What a list of runs achieved. The two numbers must never be added together: emptying the Trash
/// frees the same bytes that an earlier run moved there.
public struct ReclaimTotals: Equatable, Sendable {
    /// Space that became available, including from emptying the Trash.
    public let bytesFreedNow: Int64
    /// Moved to the Trash and not emptied by a later run. Emptying it in Finder is not logged.
    public let bytesStillInTrash: Int64

    /// `runs` may be in any order.
    public init(runs: [ReclaimRunSummary]) {
        var freed: Int64 = 0
        var inTrash: Int64 = 0
        for run in runs.sorted(by: { $0.startedAt < $1.startedAt }) {
            freed += run.bytesFreedNow
            // A run empties the Trash before it moves anything there.
            let trashOutcomes = run.outcomes.filter { $0.itemID == ScanItem.trashItemID }
            let emptied = trashOutcomes.filter { $0.disposition == .deleted }
            if !emptied.isEmpty {
                let emptiedFully = emptied.count == trashOutcomes.count
                inTrash = emptiedFully ? 0 : max(0, inTrash - emptied.reduce(0) { $0 + $1.bytesFreed })
            }
            inTrash += run.bytesMovedToTrash
        }
        bytesFreedNow = freed
        bytesStillInTrash = inTrash
    }
}

/// Persists Sweepit clean runs as newline-delimited JSON (`operations.jsonl`).
public final class OperationLogStore: @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL = OperationLogStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    public static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("Sweepit", isDirectory: true)
            .appendingPathComponent("operations.jsonl", isDirectory: false)
    }

    /// Appends one `ReclaimRunSummary` line to the local JSONL log file.
    public func append(_ summary: ReclaimRunSummary) throws {
        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let encoder = Self.makeEncoder()
        var lineData = try encoder.encode(summary)
        lineData.append(0x0A) // '\n'

        if fm.fileExists(atPath: fileURL.path) {
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: lineData)
        } else {
            try lineData.write(to: fileURL, options: .atomic)
        }
    }

    /// Loads persisted clean runs ordered newest-first (all of them when `limit` is 0), ignoring blank or malformed lines.
    public func loadRecent(limit: Int = 100) throws -> [ReclaimRunSummary] {
        lock.lock()
        defer { lock.unlock() }

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }

        let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        let decoder = Self.makeDecoder()
        var records: [ReclaimRunSummary] = []

        // Runs are appended in time order, so read back from the end and stop at `limit`.
        var end = data.endIndex
        while end > data.startIndex, limit <= 0 || records.count < limit {
            let newline = data[..<end].lastIndex(of: 0x0A)
            let line = data[(newline.map { $0 + 1 } ?? data.startIndex)..<end]
            if !line.isEmpty, let record = try? decoder.decode(ReclaimRunSummary.self, from: Data(line)) {
                records.append(record)
            }
            end = newline ?? data.startIndex
        }

        return records.sorted { $0.startedAt > $1.startedAt }
    }

    /// Removes the log file if it exists.
    public func clear() throws {
        lock.lock()
        defer { lock.unlock() }

        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
