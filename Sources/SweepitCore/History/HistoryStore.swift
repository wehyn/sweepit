import Foundation

/// Persists `HistoryData` as one small JSON file (`history.json`) next to the operation log.
///
/// An actor, so reads and writes run off the main actor. A missing, unreadable, oversized or
/// corrupt file loads as empty history and is replaced on the next write. Nothing leaves the Mac.
public actor HistoryStore {
    /// Files larger than this are treated as corrupt rather than decoded.
    public static let maxFileBytes = 8 * 1_024 * 1_024

    public nonisolated let fileURL: URL
    public nonisolated let retention: TimeInterval
    private var cached: HistoryData?

    public init(
        fileURL: URL = HistoryStore.defaultFileURL(),
        retention: TimeInterval = HistoryData.defaultRetention
    ) {
        self.fileURL = fileURL
        self.retention = retention
    }

    public static func defaultFileURL() -> URL {
        OperationLogStore.defaultFileURL()
            .deletingLastPathComponent()
            .appendingPathComponent("history.json", isDirectory: false)
    }

    /// Current history, pruned relative to `now`. Never throws: bad files load as empty.
    public func load(now: Date = Date()) -> HistoryData {
        let data = (cached ?? Self.read(from: fileURL)).pruned(now: now, retention: retention)
        cached = data
        return data
    }

    /// Records one complete scan, prunes, writes atomically and returns the new history.
    /// A failed write keeps the in-memory history so the panel still shows it this session.
    @discardableResult
    public func record(
        scanAt date: Date,
        freeBytes: Int64,
        usedBytes: Int64,
        itemBytes: [String: Int64],
        now: Date = Date()
    ) -> HistoryData {
        let updated = load(now: now).recording(
            scanAt: date,
            freeBytes: freeBytes,
            usedBytes: usedBytes,
            itemBytes: itemBytes,
            now: now,
            retention: retention
        )
        cached = updated
        try? Self.write(updated, to: fileURL)
        return updated
    }

    /// Deletes the history file and forgets the in-memory copy.
    public func forget() throws {
        cached = .empty
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }

    static func read(from url: URL) -> HistoryData {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              size.intValue <= maxFileBytes,
              let data = try? Data(contentsOf: url),
              !data.isEmpty,
              let decoded = try? makeDecoder().decode(HistoryData.self, from: data),
              decoded.version <= HistoryData.currentVersion
        else {
            return .empty
        }
        return decoded
    }

    static func write(_ history: HistoryData, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try makeEncoder().encode(history)
        try data.write(to: url, options: .atomic)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Int64(date.timeIntervalSince1970.rounded()))
        }
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
