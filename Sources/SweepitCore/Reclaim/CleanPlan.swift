import Foundation

/// One clean as shown in the confirmation dialog. A fixed value: what the user confirms is exactly what
/// runs, whatever a scan or a setting changes in the meantime.
public struct CleanPlan: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let items: [ScanItem]
    public let trashReviewItems: Bool
    /// Open apps that own some of `items`.
    public let conflicts: [RunningAppConflict]

    public init(
        id: UUID = UUID(),
        items: [ScanItem],
        trashReviewItems: Bool,
        conflicts: [RunningAppConflict] = []
    ) {
        self.id = id
        self.items = items
        self.trashReviewItems = trashReviewItems
        self.conflicts = conflicts
    }

    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    /// The part of the plan that is safe to show while the owning apps remain open.
    /// The original `items` stay fixed for execution and for the running-app safety check.
    public var visibleItems: [ScanItem] {
        guard !conflicts.isEmpty else { return items }

        return items.compactMap { item in
            let itemConflicts = conflicts.filter { $0.itemID == item.id }
            guard !itemConflicts.isEmpty else { return item }
            guard !item.children.isEmpty else { return nil }

            let openChildIDs = Set(itemConflicts.compactMap(\.childID))
            let children = item.children.filter { !openChildIDs.contains($0.id) }
            guard !children.isEmpty else { return nil }
            return item.keeping(children)
        }
    }

    public var visibleTotalBytes: Int64 { visibleItems.reduce(0) { $0 + $1.bytes } }
    public var visibleBytesToTrash: Int64 { visibleItems.bytesToTrash(trashReviewItems: trashReviewItems) }
    public var visibleTargetCount: Int { visibleItems.reduce(0) { $0 + $1.targetPaths.count } }
    public var bytesToTrash: Int64 { items.bytesToTrash(trashReviewItems: trashReviewItems) }
    public var bytesDeletedForGood: Int64 { totalBytes - bytesToTrash }
    public var targetCount: Int { items.reduce(0) { $0 + $1.targetPaths.count } }
    public var emptiesTrash: Bool { items.contains(where: \.isTrash) }
    public var requiresAdmin: Bool { items.contains(where: \.requiresAdmin) }

    public var options: ReclaimOptions {
        ReclaimOptions(trashReviewItems: trashReviewItems, skipRunningApps: true)
    }
}

private extension ScanItem {
    func keeping(_ children: [ScanChildItem]) -> ScanItem {
        ScanItem(
            id: id,
            title: title,
            subtitle: subtitle,
            risk: risk,
            category: category,
            bytes: children.reduce(0) { $0 + $1.bytes },
            itemCount: children.reduce(0) { $0 + $1.itemCount },
            targetPaths: children.map(\.path),
            children: children,
            iconHint: iconHint,
            requiresAdmin: requiresAdmin,
            lastModified: lastModified,
            permissionErrorCount: permissionErrorCount,
            alwaysMovesToTrash: alwaysMovesToTrash,
            bundleIdentifierHint: bundleIdentifierHint
        )
    }
}

/// Where cleaning a group of items leaves them.
public enum RemovalOutlook: Equatable, Sendable {
    case allToTrash
    case allForGood
    case mixed
}

extension [ScanItem] {
    public func bytesToTrash(trashReviewItems: Bool) -> Int64 {
        filter { $0.movesToTrash(trashReviewItems: trashReviewItems) }.reduce(0) { $0 + $1.bytes }
    }

    public func removalOutlook(trashReviewItems: Bool) -> RemovalOutlook {
        let movingCount = count { $0.movesToTrash(trashReviewItems: trashReviewItems) }
        if movingCount == 0 { return .allForGood }
        return movingCount == count ? .allToTrash : .mixed
    }
}

extension ReclaimEngine {
    /// The engine for one clean. When project build folders, Application Support caches or known leftovers
    /// are selected, its validator gains one exact scope per folder that the respective rules re-confirm
    /// right now. Reads the disk, so call it off the main actor.
    ///
    /// - Parameter projectFolders: Folders the user added to the built-in project folders.
    public func allowingTargets(of items: [ScanItem], projectFolders: [String]) -> ReclaimEngine {
        func paths(where matches: (ScanItem) -> Bool) -> [String] {
            items.filter(matches).flatMap { $0.children.isEmpty ? $0.targetPaths : $0.children.map(\.path) }
        }
        var validator = pathValidator
        var scanRoots: [String] = []

        let artifacts = paths { $0.id == ProjectArtifactsProbe.itemID }
        if !artifacts.isEmpty {
            scanRoots = ProjectArtifactRules.scanRoots(userFolders: projectFolders, environment: environment)
            validator = validator.addingProjectArtifactTargets(artifacts, scanRoots: scanRoots)
        }

        let appSupport = paths {
            $0.id.hasPrefix(AppSupportCachesProbe.itemIDPrefix) || $0.id == AppSupportServiceWorkersProbe.itemID
        }
        if !appSupport.isEmpty {
            validator = validator.addingAppSupportCacheTargets(appSupport)
        }

        let kinds = Set(items.compactMap { KnownCleanupKind(rawValue: $0.id) })
        if !kinds.isEmpty {
            validator = validator.addingKnownCleanupTargets(
                paths { KnownCleanupKind(rawValue: $0.id) != nil },
                kinds: kinds
            )
        }
        var engine = replacingPathValidator(validator)
        engine.projectScanRoots = scanRoots
        return engine
    }
}
