import Foundation

/// Indicates how safe a discovered item is to clear and what recovering it costs.
public enum RiskTier: String, Codable, Sendable, CaseIterable, Comparable {
    /// Regenerates automatically (caches, old logs, build intermediates).
    case safe
    /// Costs something to get back (re-downloads, simulator runtimes, old backups).
    case review
    /// Managed by macOS or the user; Sweepit displays it for awareness only.
    case manual

    public var sortOrder: Int {
        switch self {
        case .safe: 0
        case .review: 1
        case .manual: 2
        }
    }

    public var title: String {
        switch self {
        case .safe: "Safe to clear"
        case .review: "Review first"
        case .manual: "Managed by macOS"
        }
    }

    public var actionHint: String {
        switch self {
        case .safe: "Rebuilds automatically"
        case .review: "Moves to Trash"
        case .manual: "Not removed by Sweepit"
        }
    }

    public static func < (lhs: RiskTier, rhs: RiskTier) -> Bool {
        lhs.sortOrder < rhs.sortOrder
    }
}
