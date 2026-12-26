import Foundation

/// Kind of filesystem entry represented by a node in the Disk Map tree.
public enum DiskNodeKind: String, Hashable, Sendable {
    case directory
    case file
    /// A macOS package (`.app`, `.photoslibrary`, …) shown as one opaque block until drilled into.
    case bundle
    /// Synthetic "Other" block grouping many small siblings.
    case otherGroup
}

/// Immutable node in a scanned directory size hierarchy.
public struct DiskTreeNode: Identifiable, Hashable, Sendable {
    /// Standardized path for real entries, or a synthetic id for `otherGroup`.
    public let id: String
    public let name: String
    /// Standardized path. For `otherGroup` this is the parent folder path.
    public let path: String
    public let bytes: Int64
    public let itemCount: Int
    public let kind: DiskNodeKind
    /// Children sorted largest first.
    public let children: [DiskTreeNode]
    /// True when the scan stopped materializing children at this node (depth limit or bundle);
    /// `bytes` still covers the full subtree, and drilling in triggers a deeper scan.
    public let hasUnloadedChildren: Bool

    public init(
        id: String? = nil,
        name: String,
        path: String,
        bytes: Int64,
        itemCount: Int,
        kind: DiskNodeKind,
        children: [DiskTreeNode] = [],
        hasUnloadedChildren: Bool = false
    ) {
        self.id = id ?? path
        self.name = name
        self.path = path
        self.bytes = max(0, bytes)
        self.itemCount = max(0, itemCount)
        self.kind = kind
        self.children = children.sorted(by: Self.largestFirst)
        self.hasUnloadedChildren = hasUnloadedChildren
    }

    /// True when the user can drill into this node.
    public var isDrillable: Bool {
        kind == .directory || kind == .bundle
    }

    /// Finds this node or a descendant at `targetPath` (expects a standardized path).
    public func node(atPath targetPath: String) -> DiskTreeNode? {
        guard kind != .otherGroup else { return nil }
        if path == targetPath { return self }
        let prefix = path == "/" ? "/" : path + "/"
        guard targetPath.hasPrefix(prefix) else { return nil }
        for child in children {
            if let found = child.node(atPath: targetPath) { return found }
        }
        return nil
    }

    /// Deterministic ordering: bytes descending, then name, then id.
    public static func largestFirst(_ lhs: DiskTreeNode, _ rhs: DiskTreeNode) -> Bool {
        if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
        if lhs.name != rhs.name { return lhs.name < rhs.name }
        return lhs.id < rhs.id
    }

    /// Standardizes a path for ids and lookups (`~`, `.`/`..`, trailing slashes).
    public static func standardizedPath(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        var normalized = (path as NSString).standardizingPath
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }
}

/// Progressive or completed Disk Map scan result.
public struct DiskMapSnapshot: Equatable, Sendable {
    public let root: DiskTreeNode
    public let scannedAt: Date
    public let durationSeconds: TimeInterval
    public let permissionErrorCount: Int
    public let isComplete: Bool
    /// Top-level entries of `root` that have finished sizing (for progress display).
    public let completedEntries: Int
    public let totalEntries: Int

    public init(
        root: DiskTreeNode,
        scannedAt: Date = Date(),
        durationSeconds: TimeInterval = 0,
        permissionErrorCount: Int = 0,
        isComplete: Bool,
        completedEntries: Int = 0,
        totalEntries: Int = 0
    ) {
        self.root = root
        self.scannedAt = scannedAt
        self.durationSeconds = max(0, durationSeconds)
        self.permissionErrorCount = max(0, permissionErrorCount)
        self.isComplete = isComplete
        self.completedEntries = max(0, completedEntries)
        self.totalEntries = max(0, totalEntries)
    }
}

/// Links a Disk Map path to a selectable Clean tab item or child.
public struct DiskReclaimMatch: Hashable, Sendable {
    public let risk: RiskTier
    public let scanItemID: String
    /// Set when the match is one `ScanChildItem` inside a grouped item.
    public let childID: String?
    public let title: String

    public init(risk: RiskTier, scanItemID: String, childID: String? = nil, title: String) {
        self.risk = risk
        self.scanItemID = scanItemID
        self.childID = childID
        self.title = title
    }
}

/// Pure lookup from standardized path to the Clean selection unit that covers exactly that path.
///
/// Only exact path matches count, and only when toggling the match would queue exactly that path:
/// a leaf `ScanItem` with a single target path, or a single `ScanChildItem`. Items spanning several
/// paths (old log files, simulator runtimes in two roots) are not matched, so "+ Clean" on a tile can
/// never queue more than the tile shows. `.manual` and zero-byte items are never matched.
public struct DiskReclaimIndex: Sendable {
    private let matchesByPath: [String: DiskReclaimMatch]

    public static let empty = DiskReclaimIndex(snapshot: ScanSnapshot(
        items: [],
        completedProbes: 0,
        totalProbes: 0,
        isComplete: false
    ))

    public init(snapshot: ScanSnapshot) {
        var lookup: [String: DiskReclaimMatch] = [:]

        func register(_ path: String, _ match: DiskReclaimMatch) {
            let key = DiskTreeNode.standardizedPath(path)
            guard !key.isEmpty else { return }
            // Prefer the safer tier if two probes ever report the same path.
            if let existing = lookup[key], existing.risk <= match.risk { return }
            lookup[key] = match
        }

        for item in snapshot.items where item.isSelectable {
            if item.children.isEmpty {
                guard item.targetPaths.count == 1, let path = item.targetPaths.first else { continue }
                register(path, DiskReclaimMatch(risk: item.risk, scanItemID: item.id, title: item.title))
            } else {
                for child in item.children where child.bytes > 0 {
                    register(child.path, DiskReclaimMatch(
                        risk: item.risk,
                        scanItemID: item.id,
                        childID: child.id,
                        title: child.title
                    ))
                }
            }
        }
        matchesByPath = lookup
    }

    public func match(for node: DiskTreeNode) -> DiskReclaimMatch? {
        guard node.kind != .otherGroup else { return nil }
        return matchesByPath[node.path]
    }
}

extension [String: DiskTreeNode] {
    /// Stores a new scan of the folder at `path` and drops earlier scans of anything inside it.
    public mutating func replaceFolder(at path: String, with node: DiskTreeNode) {
        let prefix = path == "/" ? "/" : path + "/"
        self = filter { !$0.key.hasPrefix(prefix) }
        self[path] = node
    }
}
