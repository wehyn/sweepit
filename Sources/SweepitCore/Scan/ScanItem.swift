import Foundation

public enum ScanCategory: String, Codable, Sendable, CaseIterable {
    case developer
    case caches
    case logs
    case trash
    case downloads
    case system
}

public enum ScanIconHint: String, Codable, Sendable {
    case xcode
    case terminal
    case chrome
    case spotify
    case discord
    case cache
    case trash
    case console
    case installer
    case backup
    case timeMachine
    case folder
}

/// A single inspectable sub-entry inside a grouped `ScanItem` (e.g. one app cache folder or one `.dmg` installer).
public struct ScanChildItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let bundleIdentifierHint: String?
    public let path: String
    public let bytes: Int64
    public let itemCount: Int
    public let lastModified: Date?

    public init(
        id: String,
        title: String,
        bundleIdentifierHint: String? = nil,
        path: String,
        bytes: Int64,
        itemCount: Int = 1,
        lastModified: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.bundleIdentifierHint = bundleIdentifierHint
        self.path = path
        self.bytes = max(0, bytes)
        self.itemCount = max(0, itemCount)
        self.lastModified = lastModified
    }
}

/// A single cleanable or informational storage finding produced by a probe.
public struct ScanItem: Identifiable, Hashable, Sendable {
    /// ID of the item `TrashProbe` reports for `~/.Trash`.
    public static let trashItemID = "user-trash"

    public let id: String
    public let title: String
    public let subtitle: String
    public let risk: RiskTier
    public let category: ScanCategory
    public let bytes: Int64
    public let itemCount: Int
    public let targetPaths: [String]
    public let children: [ScanChildItem]
    public let iconHint: ScanIconHint
    public let requiresAdmin: Bool
    public let lastModified: Date?
    public let permissionErrorCount: Int
    /// When `true`, `ReclaimEngine` moves this Review item to Trash even if "Trash review items" is off.
    public let alwaysMovesToTrash: Bool
    /// Optional owning application bundle identifier for icon resolution and running-app protection.
    public let bundleIdentifierHint: String?

    public init(
        id: String,
        title: String,
        subtitle: String,
        risk: RiskTier,
        category: ScanCategory,
        bytes: Int64,
        itemCount: Int,
        targetPaths: [String],
        children: [ScanChildItem] = [],
        iconHint: ScanIconHint,
        requiresAdmin: Bool = false,
        lastModified: Date? = nil,
        permissionErrorCount: Int = 0,
        alwaysMovesToTrash: Bool = false,
        bundleIdentifierHint: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.risk = risk
        self.category = category
        self.bytes = max(0, bytes)
        self.itemCount = max(0, itemCount)
        self.targetPaths = targetPaths
        self.children = children
        self.iconHint = iconHint
        self.requiresAdmin = requiresAdmin
        self.lastModified = lastModified
        self.permissionErrorCount = max(0, permissionErrorCount)
        self.alwaysMovesToTrash = alwaysMovesToTrash
        self.bundleIdentifierHint = bundleIdentifierHint
    }

    public var isSelectable: Bool {
        risk != .manual && bytes > 0
    }

    /// `true` for the user's Trash itself.
    public var isTrash: Bool {
        id == Self.trashItemID
    }

    /// Whether cleaning this item moves it to the Trash instead of deleting it for good.
    /// Shared by `ReclaimEngine` and the UI. Admin removals and emptying the Trash are always permanent.
    public func movesToTrash(trashReviewItems: Bool) -> Bool {
        guard !isTrash, !requiresAdmin else { return false }
        return risk == .review && (trashReviewItems || alwaysMovesToTrash)
    }

    /// `true` when bulk selection must skip this item, so only the user can pick it.
    public var isSelectedOnlyByHand: Bool {
        isTrash
    }
}

/// Incremental or completed scan snapshot emitted by `ScanEngine`.
public struct ScanSnapshot: Equatable, Sendable {
    public let items: [ScanItem]
    public let completedProbes: Int
    public let totalProbes: Int
    /// Checks that failed, or found nothing because they weren't allowed to look. There may be more to clean.
    public let unfinishedProbes: Int
    public let isComplete: Bool
    public let scannedAt: Date
    public let durationSeconds: TimeInterval

    public init(
        items: [ScanItem],
        completedProbes: Int,
        totalProbes: Int,
        unfinishedProbes: Int = 0,
        isComplete: Bool,
        scannedAt: Date = Date(),
        durationSeconds: TimeInterval = 0
    ) {
        self.items = items
        self.completedProbes = completedProbes
        self.totalProbes = totalProbes
        self.unfinishedProbes = unfinishedProbes
        self.isComplete = isComplete
        self.scannedAt = scannedAt
        self.durationSeconds = durationSeconds
    }

    public func items(for risk: RiskTier) -> [ScanItem] {
        items
            .filter { $0.risk == risk }
            .sorted { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                return lhs.title < rhs.title
            }
    }

    public var safeBytes: Int64 {
        items.filter { $0.risk == .safe }.reduce(0) { $0 + $1.bytes }
    }

    public var reviewBytes: Int64 {
        items.filter { $0.risk == .review }.reduce(0) { $0 + $1.bytes }
    }

    public var manualBytes: Int64 {
        items.filter { $0.risk == .manual }.reduce(0) { $0 + $1.bytes }
    }

    public var reclaimableBytes: Int64 {
        safeBytes + reviewBytes
    }

    public var cleanableItemCount: Int {
        items.filter { $0.risk != .manual }.count
    }

    public var totalPermissionErrors: Int {
        items.reduce(0) { $0 + $1.permissionErrorCount }
    }
}
