import Foundation

/// Snapshot of a mounted volume's total, used, and available space.
public struct VolumeSummary: Equatable, Sendable {
    public let name: String
    public let mountPath: String
    public let totalBytes: Int64
    public let availableBytes: Int64

    public init(name: String, mountPath: String, totalBytes: Int64, availableBytes: Int64) {
        self.name = name
        self.mountPath = mountPath
        self.totalBytes = max(0, totalBytes)
        self.availableBytes = min(max(0, availableBytes), max(0, totalBytes))
    }

    public var usedBytes: Int64 {
        max(0, totalBytes - availableBytes)
    }

    /// Fraction of the volume currently occupied, clamped to 0...1.
    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
    }

    public var usedPercent: Int {
        Int((usedFraction * 100).rounded())
    }

    /// Reads capacity metrics for the specified volume path (defaults to `/`).
    public static func current(at path: String = "/") -> VolumeSummary? {
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]

        guard let values = try? url.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity else {
            return nil
        }

        let available: Int64
        if let important = values.volumeAvailableCapacityForImportantUsage {
            available = important
        } else if let standard = values.volumeAvailableCapacity {
            available = Int64(standard)
        } else {
            return nil
        }

        let name = values.volumeName ?? "Macintosh HD"
        return VolumeSummary(
            name: name,
            mountPath: path,
            totalBytes: Int64(total),
            availableBytes: available
        )
    }
}

/// Consistent decimal gigabyte/byte formatting matching macOS Finder & Storage Settings.
public enum ByteFormatting {
    /// Formats bytes using macOS decimal units (1 GB = 1,000,000,000 bytes), e.g. `113.2 GB`.
    public static func string(from bytes: Int64) -> String {
        let clamped = max(0, bytes)
        let formatter = ByteCountFormatter()
        formatter.countStyle = .decimal
        formatter.allowedUnits = [.useGB, .useTB, .useMB]
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: clamped)
    }

    /// Compact menu-bar label, e.g. `113 GB` or `1.2 TB`.
    public static func compactMenuBar(from bytes: Int64) -> String {
        let clamped = Double(max(0, bytes))
        let tb = 1_000_000_000_000.0
        let gb = 1_000_000_000.0
        let mb = 1_000_000.0

        if clamped >= tb {
            return String(format: "%.1f TB", clamped / tb)
        } else if clamped >= 10 * gb {
            return String(format: "%.0f GB", clamped / gb)
        } else if clamped >= gb {
            return String(format: "%.1f GB", clamped / gb)
        } else {
            return String(format: "%.0f MB", clamped / mb)
        }
    }

    /// Adaptive decimal byte formatting across bytes, KB, MB, GB, and TB (for Disk Map tiles & inspector).
    public static func adaptive(from bytes: Int64) -> String {
        let clamped = max(0, bytes)
        let formatter = ByteCountFormatter()
        formatter.countStyle = .decimal
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: clamped)
    }
}
