import Foundation

/// Thresholds offered for the opt-in low-space alert.
public enum LowSpaceThreshold: Int, CaseIterable, Codable, Sendable, Identifiable {
    case gb10 = 10
    case gb20 = 20
    case gb50 = 50

    public var id: Int { rawValue }

    public var bytes: Int64 { Int64(rawValue) * 1_000_000_000 }

    public var title: String { "\(rawValue) GB" }

    /// Free space must climb this far above the threshold before the alert re-arms.
    public var hysteresisBytes: Int64 { max(1_000_000_000, bytes / 10) }
}

/// Fire-once state machine for the low-space alert.
///
/// Armed: the first reading below the threshold fires and latches. Latched: stays quiet until free
/// space rises above threshold + hysteresis, which re-arms it. Readings in between change nothing.
public struct LowSpaceAlertState: Equatable, Sendable {
    public private(set) var isLatched: Bool

    public init(isLatched: Bool = false) {
        self.isLatched = isLatched
    }

    /// Feeds one free-space reading. Returns `true` exactly when a notification should be posted.
    public mutating func evaluate(freeBytes: Int64, threshold: LowSpaceThreshold) -> Bool {
        if isLatched {
            if freeBytes > threshold.bytes + threshold.hysteresisBytes {
                isLatched = false
            }
            return false
        }
        if freeBytes < threshold.bytes {
            isLatched = true
            return true
        }
        return false
    }
}
