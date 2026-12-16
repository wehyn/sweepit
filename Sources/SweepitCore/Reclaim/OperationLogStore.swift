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

    public var cleanedCount: Int {
        deletedCount + trashedCount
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

    /// Loads persisted clean runs ordered newest-first, ignoring blank or malformed lines.
    public func loadRecent(limit: Int = 100) throws -> [ReclaimRunSummary] {
        lock.lock()
        defer { lock.unlock() }

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }

        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty else { return [] }

        let decoder = Self.makeDecoder()
        let lines = data.split(separator: 0x0A)
        var records: [ReclaimRunSummary] = []
        records.reserveCapacity(lines.count)

        for slice in lines {
            guard !slice.isEmpty else { continue }
            if let record = try? decoder.decode(ReclaimRunSummary.self, from: Data(slice)) {
                records.append(record)
            }
        }

        records.sort { $0.startedAt > $1.startedAt }
        if limit > 0 && records.count > limit {
            return Array(records.prefix(limit))
        }
        return records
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
