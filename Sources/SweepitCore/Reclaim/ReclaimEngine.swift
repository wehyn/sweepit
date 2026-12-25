import Darwin
import Foundation

/// Result of a one-off macOS administrator removal request (no persistent helper daemon).
public enum AdminRemovalResult: Equatable, Sendable {
    case succeeded
    case cancelled
    case failed(String)
}

/// Live progress snapshot emitted while `ReclaimEngine` processes targets.
public struct ReclaimProgress: Equatable, Sendable {
    public let completedTargets: Int
    public let totalTargets: Int
    public let currentItemTitle: String
    public let bytesFreedSoFar: Int64

    public init(
        completedTargets: Int,
        totalTargets: Int,
        currentItemTitle: String,
        bytesFreedSoFar: Int64
    ) {
        self.completedTargets = completedTargets
        self.totalTargets = totalTargets
        self.currentItemTitle = currentItemTitle
        self.bytesFreedSoFar = bytesFreedSoFar
    }
}

/// Configuration options for a reclaim run.
public struct ReclaimOptions: Equatable, Sendable {
    /// When `true`, `.review` items move to Trash instead of being permanently deleted.
    public let trashReviewItems: Bool
    /// When `true`, items belonging to currently running applications are skipped cleanly.
    public let skipRunningApps: Bool
    /// When `true`, targets that a running process was started from are skipped cleanly.
    public let skipPathsInUse: Bool

    public init(
        trashReviewItems: Bool = true,
        skipRunningApps: Bool = true,
        skipPathsInUse: Bool = true
    ) {
        self.trashReviewItems = trashReviewItems
        self.skipRunningApps = skipRunningApps
        self.skipPathsInUse = skipPathsInUse
    }
}

/// Why the engine itself refuses a target that `PathValidator` accepts.
private enum ReclaimRefusal: Error, LocalizedError {
    case otherVolume(String)
    case unreadableFolder(String)
    case notARuntimeImage(String)
    case stillThere(String)

    var errorDescription: String? {
        switch self {
        case .otherVolume(let path):
            "Refused because another volume is mounted at or inside this folder: \(path)"
        case .unreadableFolder(let path):
            "Refused because part of this folder can't be read, so its contents are unknown: \(path)"
        case .notARuntimeImage(let path):
            "Refused because this folder holds no files: \(path)"
        case .stillThere(let path):
            "Still there after the administrator removal: \(path)"
        }
    }
}

/// Single validated removal engine for Sweepit.
/// Every deletion or Trash move passes through `PathValidator` immediately before touching disk.
public struct ReclaimEngine: Sendable {
    public typealias RunningBundleIDsProvider = @Sendable () -> Set<String>
    public typealias RunningAppNamesProvider = @Sendable () -> Set<String>
    public typealias CommandLinesProvider = @Sendable () -> [String]
    public typealias TrashHandler = @Sendable (URL) throws -> URL?
    public typealias AdminRemover = @Sendable ([String]) async -> AdminRemovalResult

    private enum RemovalMode {
        case delete
        case trash
    }

    private struct WorkUnit: Sendable {
        let item: ScanItem
        let child: ScanChildItem?
        let path: String
        let expectedKind: FileEntryKind?
        let needsAdmin: Bool

        var title: String { child?.title ?? item.title }

        func outcome(
            _ disposition: ReclaimDisposition,
            bytes: Int64 = 0,
            reason: String? = nil,
            path: String? = nil
        ) -> ReclaimTargetOutcome {
            ReclaimTargetOutcome(
                itemID: child?.id ?? item.id,
                itemTitle: title,
                path: path ?? self.path,
                risk: item.risk,
                disposition: disposition,
                bytesFreed: bytes,
                reason: reason
            )
        }
    }

    /// What became of one entry that passed every check.
    private enum Removal {
        case removed(ReclaimDisposition, bytes: Int64)
        /// Deleting stopped part-way: `bytes` are gone, the rest is still there.
        case partlyRemoved(bytes: Int64, reason: String)
        /// Not touched: the user pressed Stop or its app is running.
        case stopped(reason: String)
    }

    /// Running apps and processes, read again during the run so an app opened mid-clean is protected.
    private struct InUseCheck {
        let engine: ReclaimEngine
        let options: ReclaimOptions
        private var bundleIDs: Set<String> = []
        private var names: Set<String> = []
        private var runningAppsReadAt: ContinuousClock.Instant?
        private var commandLines: [String] = []
        private var commandLinesReadAt: ContinuousClock.Instant?
        /// By the folder whose files show the activity: many build folders can share one repository.
        private var projectIsIdle: [String: (value: Bool, readAt: ContinuousClock.Instant)] = [:]

        init(engine: ReclaimEngine, options: ReclaimOptions) {
            self.engine = engine
            self.options = options
        }

        /// Why `unit` must be left alone right now, or `nil`.
        mutating func reason(for unit: WorkUnit) -> String? {
            let now = ContinuousClock.now
            func isStale(_ readAt: ContinuousClock.Instant?, _ maxAge: Duration) -> Bool {
                readAt.map { now - $0 >= maxAge } ?? true
            }
            if unit.item.id == ProjectArtifactsProbe.itemID {
                let project = (unit.path as NSString).deletingLastPathComponent
                let scanRoot = engine.projectScanRoots.first { unit.path.hasPrefix($0 + "/") } ?? project
                let root = ProjectArtifactRules.activityRoot(for: project, scanRoot: scanRoot)
                if isStale(projectIsIdle[root]?.readAt, engine.projectActivityMaxAge) {
                    do {
                        let isIdle = try ProjectArtifactRules.isIdle(activityRoot: root, now: engine.environment.now)
                        projectIsIdle[root] = (isIdle, now)
                    } catch {
                        // Only thrown after Stop, which every caller checks next.
                        return nil
                    }
                }
                if projectIsIdle[root]?.value == false { return ReclaimEngine.changedReason }
            }
            if options.skipRunningApps {
                if isStale(runningAppsReadAt, engine.runningAppsMaxAge) {
                    bundleIDs = engine.runningBundleIDsProvider()
                    names = engine.runningAppNamesProvider()
                    runningAppsReadAt = now
                }
                let running = if let child = unit.child {
                    engine.runningAppDetector.runningBundleID(
                        for: child, in: unit.item, runningBundleIDs: bundleIDs, runningAppNames: names
                    )
                } else {
                    engine.runningAppDetector.runningBundleID(
                        for: unit.item, runningBundleIDs: bundleIDs, runningAppNames: names
                    )
                }
                if let running { return "Skipped because \(running) is currently running" }
            }
            if options.skipPathsInUse {
                // Reading command lines starts `ps`, so not for every target.
                if isStale(commandLinesReadAt, engine.commandLinesMaxAge) {
                    commandLines = engine.commandLinesProvider()
                    commandLinesReadAt = now
                }
                if PathsInUse.contains(unit.path, commandLines: commandLines) {
                    return "Skipped because \(PathsInUse.processLabel) is currently running"
                }
            }
            return nil
        }
    }

    /// Logged for everything left when the user pressed Stop.
    static let cancelledReason = "Cancelled"
    private static let changedReason = "Skipped because it changed since the scan"

    public let environment: ProbeEnvironment
    public private(set) var pathValidator: PathValidator
    public let walker: DirectoryWalker
    public let runningAppDetector: RunningAppDetector
    public let operationLog: OperationLogStore?

    private let runningBundleIDsProvider: RunningBundleIDsProvider
    private let runningAppNamesProvider: RunningAppNamesProvider
    private let commandLinesProvider: CommandLinesProvider
    private let trashHandler: TrashHandler
    private let adminRemover: AdminRemover
    /// How long one reading of the running apps may be reused. It takes a few milliseconds, which adds
    /// up in a folder with thousands of entries.
    var runningAppsMaxAge: Duration = .milliseconds(100)
    /// How long one reading of the running processes' command lines may be reused.
    var commandLinesMaxAge: Duration = .seconds(3)
    /// How long one look at a project's files may be reused. A large repository takes a moment to walk.
    var projectActivityMaxAge: Duration = .seconds(10)
    /// Folders the project scan covers, to find the repository a build folder belongs to.
    var projectScanRoots: [String] = []
    /// Lets tests simulate a mounted volume without mounting anything.
    var mountPointCheck: @Sendable (String) -> Bool = ReclaimEngine.isMountPoint

    public init(
        environment: ProbeEnvironment = .live(),
        pathValidator: PathValidator? = nil,
        walker: DirectoryWalker = DirectoryWalker(),
        runningAppDetector: RunningAppDetector = RunningAppDetector(),
        operationLog: OperationLogStore? = OperationLogStore(),
        runningBundleIDsProvider: @escaping RunningBundleIDsProvider = { [] },
        runningAppNamesProvider: @escaping RunningAppNamesProvider = { [] },
        commandLinesProvider: @escaping CommandLinesProvider = { [] },
        trashHandler: @escaping TrashHandler = ReclaimEngine.defaultTrashHandler,
        adminRemover: @escaping AdminRemover = ReclaimEngine.defaultAdminRemover
    ) {
        self.environment = environment
        self.pathValidator = pathValidator ?? PathValidator(environment: environment)
        self.walker = walker
        self.runningAppDetector = runningAppDetector
        self.operationLog = operationLog
        self.runningBundleIDsProvider = runningBundleIDsProvider
        self.runningAppNamesProvider = runningAppNamesProvider
        self.commandLinesProvider = commandLinesProvider
        self.trashHandler = trashHandler
        self.adminRemover = adminRemover
    }

    /// The same engine (walker, running-app check, Trash handler, operation log) with a different
    /// validator, e.g. `PathValidator.forAppOwnedTargets` for one app's cache clear or uninstall.
    public func replacingPathValidator(_ validator: PathValidator) -> ReclaimEngine {
        var copy = self
        copy.pathValidator = validator
        return copy
    }

    /// Executes a validated reclaim run over the selected `ScanItem`s.
    public func reclaim(
        items: [ScanItem],
        options: ReclaimOptions = ReclaimOptions(),
        expectedKindsByPath: [String: FileEntryKind] = [:],
        onProgress: (@Sendable (ReclaimProgress) -> Void)? = nil
    ) async -> ReclaimRunSummary {
        let startedAt = Date()
        let workUnits = buildWorkUnits(from: items, expectedKindsByPath: expectedKindsByPath)
        var inUse = InUseCheck(engine: self, options: options)

        var outcomes: [ReclaimTargetOutcome] = []
        outcomes.reserveCapacity(workUnits.count)

        var bytesFreedSoFar: Int64 = 0
        let totalTargets = workUnits.count
        var adminUnits: [WorkUnit] = []

        for (index, unit) in workUnits.enumerated() {
            onProgress?(
                ReclaimProgress(
                    completedTargets: index,
                    totalTargets: totalTargets,
                    currentItemTitle: unit.title,
                    bytesFreedSoFar: bytesFreedSoFar
                )
            )

            if Task.isCancelled {
                outcomes.append(unit.outcome(.skipped, reason: Self.cancelledReason))
                continue
            }

            // Never touch `.manual` items even if a caller passes one in.
            if unit.item.risk == .manual {
                outcomes.append(unit.outcome(.skipped, reason: "Managed by macOS — not removed by Sweepit"))
                continue
            }

            // Skip active app caches cleanly when requested.
            if let reason = inUse.reason(for: unit) {
                outcomes.append(unit.outcome(.skipped, reason: reason))
                continue
            }

            // `buildWorkUnits` puts these last, so they share one password prompt after the loop.
            if unit.needsAdmin {
                adminUnits.append(unit)
                continue
            }

            let mode = removalMode(for: unit, options: options)
            let unitOutcomes = await executeValidatedTarget(unit: unit, mode: mode, inUse: &inUse)
            bytesFreedSoFar += unitOutcomes.reduce(0) { $0 + $1.bytesFreed }
            outcomes += unitOutcomes
        }

        if !adminUnits.isEmpty {
            let adminOutcomes = await executeAdminRemoval(units: adminUnits, inUse: &inUse)
            bytesFreedSoFar += adminOutcomes.reduce(0) { $0 + $1.bytesFreed }
            outcomes += adminOutcomes
        }

        onProgress?(
            ReclaimProgress(
                completedTargets: totalTargets,
                totalTargets: totalTargets,
                currentItemTitle: "",
                bytesFreedSoFar: bytesFreedSoFar
            )
        )

        let summary = ReclaimRunSummary(
            startedAt: startedAt,
            finishedAt: Date(),
            outcomes: outcomes
        )

        if let operationLog, !outcomes.isEmpty {
            try? operationLog.append(summary)
        }

        return summary
    }

    // MARK: - Single Validated Delete Path

    /// The single validated removal path through which every target without admin rights must pass.
    /// A target that was only partly removed gets one outcome per result, all with the same path.
    private func executeValidatedTarget(
        unit: WorkUnit,
        mode: RemovalMode,
        inUse: inout InUseCheck
    ) async -> [ReclaimTargetOutcome] {
        do {
            let validated = try pathValidator.validate(unit.path, expectedKind: unit.expectedKind)
            if validated.preserveContainer && validated.kind == .directory {
                return try await clearContainerContents(container: validated, unit: unit, mode: mode, inUse: &inUse)
            }

            switch try await removeEntry(at: validated.path, expectedKind: validated.kind, unit: unit, mode: mode, inUse: &inUse) {
            case .removed(let disposition, let bytes):
                return [unit.outcome(disposition, bytes: bytes, path: validated.path)]
            case .partlyRemoved(let bytes, let reason):
                let failure = unit.outcome(.failed, reason: reason, path: validated.path)
                return bytes > 0 ? [unit.outcome(.deleted, bytes: bytes, path: validated.path), failure] : [failure]
            case .stopped(let reason):
                return [unit.outcome(.skipped, reason: reason, path: validated.path)]
            }
        } catch PathValidationError.itemNotFound {
            return [unit.outcome(.skipped, reason: "Already removed or missing")]
        } catch {
            return [unit.outcome(.failed, reason: error.localizedDescription)]
        }
    }

    private func clearContainerContents(
        container: ValidatedTarget,
        unit: WorkUnit,
        mode: RemovalMode,
        inUse: inout InUseCheck
    ) async throws -> [ReclaimTargetOutcome] {
        if mountPointCheck(container.path) { throw ReclaimRefusal.otherVolume(container.path) }
        let entries = try FileManager.default.contentsOfDirectory(atPath: container.path)
        guard !entries.isEmpty else {
            return [unit.outcome(.skipped, reason: "Already empty", path: container.path)]
        }

        var freedBytes: Int64 = 0
        var removedCount = 0
        var failures: [String] = []
        var stopReason: String?

        for name in entries {
            do {
                let childPath = POSIXWalk.childPath(container.path, name)
                switch try await removeEntry(at: childPath, expectedKind: nil, unit: unit, mode: mode, inUse: &inUse) {
                case .removed(_, let bytes):
                    freedBytes += bytes
                    removedCount += 1
                case .partlyRemoved(let bytes, let reason):
                    freedBytes += bytes
                    failures.append(reason)
                case .stopped(let reason):
                    stopReason = reason
                }
            } catch PathValidationError.itemNotFound {
                continue
            } catch {
                failures.append(error.localizedDescription)
            }
            if stopReason != nil { break }
        }

        var outcomes: [ReclaimTargetOutcome] = []
        if removedCount > 0 || freedBytes > 0 {
            outcomes.append(unit.outcome(mode == .trash ? .trashed : .deleted, bytes: freedBytes, path: container.path))
        }
        if let first = failures.first {
            let count = failures.count == 1 ? "1 item" : "\(failures.count) items"
            outcomes.append(unit.outcome(.failed, reason: "\(count) could not be removed: \(first)", path: container.path))
        }
        if let stopReason {
            outcomes.append(unit.outcome(.skipped, reason: stopReason, path: container.path))
        }
        return outcomes.isEmpty
            ? [unit.outcome(.skipped, reason: "Already removed", path: container.path)]
            : outcomes
    }

    /// Measures first, because that can take seconds, then repeats every check right before the change.
    /// Entries are measured one by one after their siblings are gone, so a file hard-linked from two of
    /// them counts once, with the last link.
    private func removeEntry(
        at path: String,
        expectedKind: FileEntryKind?,
        unit: WorkUnit,
        mode: RemovalMode,
        inUse: inout InUseCheck
    ) async throws -> Removal {
        if Task.isCancelled { return .stopped(reason: Self.cancelledReason) }
        let before: WalkSummary
        do {
            before = try measureOnOneVolume(path)
        } catch is CancellationError {
            return .stopped(reason: Self.cancelledReason)
        }
        if isFreshLog(unit: unit, measured: before) {
            return .stopped(reason: Self.changedReason)
        }
        if let reason = inUse.reason(for: unit) { return .stopped(reason: reason) }
        if Task.isCancelled { return .stopped(reason: Self.cancelledReason) }
        let target = try pathValidator.validate(path, expectedKind: expectedKind)
        if let mountPoint = mountPoint(above: target) { throw ReclaimRefusal.otherVolume(mountPoint) }

        switch mode {
        case .trash:
            _ = try trashHandler(URL(fileURLWithPath: target.path))
            return .removed(.trashed, bytes: before.reclaimableBytes)
        case .delete:
            let folder = try pathValidator.openParentFolder(of: target)
            defer { close(folder) }
            do {
                try AnchoredRemoval.remove(target, in: folder)
                return .removed(.deleted, bytes: before.reclaimableBytes)
            } catch let refusal as PathValidationError {
                // Only thrown before anything is deleted.
                throw refusal
            } catch {
                // Some of the tree may already be gone.
                return .partlyRemoved(
                    bytes: await bytesFreed(at: target.path, since: before),
                    reason: error.localizedDescription
                )
            }
        }
    }

    /// Measures all of `path`, refusing it when any of it lives on another volume.
    ///
    /// Folders that can't be read are allowed here: this process could not delete through them either.
    /// `executeAdminRemoval` is stricter, because root can.
    private func measureOnOneVolume(_ path: String) throws -> WalkSummary {
        let summary = try walker.measure(at: path)
        if summary.containsOtherVolume || mountPointCheck(path) {
            throw ReclaimRefusal.otherVolume(path)
        }
        return summary
    }

    /// A folder between the scope root and `target` where another volume is mounted, if any.
    private func mountPoint(above target: ValidatedTarget) -> String? {
        var folder = (target.path as NSString).deletingLastPathComponent
        while folder.hasPrefix(target.scopeRoot + "/") {
            if mountPointCheck(folder) { return folder }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// `true` when `path` is on a different volume than the folder it sits in.
    static func isMountPoint(_ path: String) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        guard case .success(let entry) = POSIXWalk.lstatEntry(path),
              case .success(let folder) = POSIXWalk.lstatEntry(parent)
        else { return false }
        return POSIXWalk.isOnOtherVolume(entry, rootDevice: folder.st_dev)
    }

    /// A log the scan listed as old but that was written to since.
    private func isFreshLog(unit: WorkUnit, measured: WalkSummary) -> Bool {
        guard unit.item.id == "user-logs", let modified = measured.mostRecentModificationDate else { return false }
        return modified > environment.now.addingTimeInterval(-Double(OldUserLogsProbe().maxAgeDays) * 86_400)
    }

    /// Space a removal that failed part-way did free. 0 when that can't be told for sure.
    private func bytesFreed(at path: String, since before: WalkSummary) async -> Int64 {
        // Detached, so pressing Stop does not cut this measurement short.
        let after = await Task.detached { [walker] in try? walker.measure(at: path) }.value
        guard let after, after.permissionErrorCount <= before.permissionErrorCount else { return 0 }
        return max(0, before.reclaimableBytes - after.reclaimableBytes)
    }

    // MARK: - Admin Removal

    /// Removes system paths with one password prompt for all of them, and reports each path by what is
    /// really gone afterwards. Admin removals are always permanent.
    private func executeAdminRemoval(
        units: [WorkUnit],
        inUse: inout InUseCheck
    ) async -> [ReclaimTargetOutcome] {
        var outcomes: [ReclaimTargetOutcome] = []
        var measured: [(unit: WorkUnit, target: ValidatedTarget, before: WalkSummary)] = []

        for unit in units {
            let targets: [String]
            do {
                let validated = try pathValidator.validate(unit.path, expectedKind: unit.expectedKind)
                if mountPointCheck(validated.path) { throw ReclaimRefusal.otherVolume(validated.path) }
                targets = validated.preserveContainer && validated.kind == .directory
                    ? try FileManager.default.contentsOfDirectory(atPath: validated.path)
                        .map { POSIXWalk.childPath(validated.path, $0) }
                    : [validated.path]
            } catch {
                outcomes.append(adminFailure(error, unit: unit, path: unit.path))
                continue
            }
            if targets.isEmpty {
                outcomes.append(unit.outcome(.skipped, reason: "Already empty"))
            }
            for path in targets {
                do {
                    let target = try pathValidator.validate(path)
                    let before = try measureOnOneVolume(target.path)
                    // Root could delete through a folder this process can't look into.
                    if before.permissionErrorCount > 0 { throw ReclaimRefusal.unreadableFolder(target.path) }
                    if before.itemCount == 0 { throw ReclaimRefusal.notARuntimeImage(target.path) }
                    measured.append((unit, target, before))
                } catch {
                    outcomes.append(adminFailure(error, unit: unit, path: path))
                }
            }
        }

        // Nothing can be checked once the password prompt is up, so check everything again now.
        var ready: [(unit: WorkUnit, target: ValidatedTarget, before: WalkSummary)] = []
        for entry in measured {
            if let reason = inUse.reason(for: entry.unit) {
                outcomes.append(entry.unit.outcome(.skipped, reason: reason, path: entry.target.path))
                continue
            }
            do {
                _ = try pathValidator.validate(entry.target.path, expectedKind: entry.target.kind)
                ready.append(entry)
            } catch {
                outcomes.append(adminFailure(error, unit: entry.unit, path: entry.target.path))
            }
        }
        guard !ready.isEmpty else { return outcomes }
        if Task.isCancelled {
            return outcomes + ready.map {
                $0.unit.outcome(.skipped, reason: Self.cancelledReason, path: $0.target.path)
            }
        }

        let result = await adminRemover(ready.map(\.target.path))

        for (unit, target, before) in ready {
            if case .failure(let failure) = POSIXWalk.lstatEntry(target.path), failure.code == ENOENT {
                outcomes.append(unit.outcome(.deleted, bytes: before.reclaimableBytes, path: target.path))
                continue
            }
            let freed = await bytesFreed(at: target.path, since: before)
            if freed > 0 {
                outcomes.append(unit.outcome(.deleted, bytes: freed, path: target.path))
            }
            switch result {
            case .succeeded:
                let reason = ReclaimRefusal.stillThere(target.path).localizedDescription
                outcomes.append(unit.outcome(.failed, reason: reason, path: target.path))
            case .cancelled:
                let reason = "Skipped — administrator authorization was cancelled"
                outcomes.append(unit.outcome(.skipped, reason: reason, path: target.path))
            case .failed(let message):
                let reason = message.isEmpty ? "Administrator removal failed" : message
                outcomes.append(unit.outcome(.failed, reason: reason, path: target.path))
            }
        }
        return outcomes
    }

    private func adminFailure(_ error: any Error, unit: WorkUnit, path: String) -> ReclaimTargetOutcome {
        switch error {
        case PathValidationError.itemNotFound:
            unit.outcome(.skipped, reason: "Already removed or missing", path: path)
        case is CancellationError:
            unit.outcome(.skipped, reason: Self.cancelledReason, path: path)
        default:
            unit.outcome(.failed, reason: error.localizedDescription, path: path)
        }
    }

    // MARK: - Work Unit Expansion

    private func buildWorkUnits(
        from items: [ScanItem],
        expectedKindsByPath: [String: FileEntryKind]
    ) -> [WorkUnit] {
        func unit(_ item: ScanItem, _ child: ScanChildItem?, _ path: String) -> WorkUnit {
            WorkUnit(
                item: item,
                child: child,
                path: path,
                expectedKind: expectedKindsByPath[path]
                    ?? expectedKindsByPath[PathValidator.normalize(path)]
                    ?? inferredExpectedKind(itemID: item.id, path: path),
                needsAdmin: item.requiresAdmin && !isUnderHome(path)
            )
        }
        let units = items.flatMap { item in
            item.children.isEmpty
                ? item.targetPaths.map { unit(item, nil, $0) }
                : item.children.map { unit(item, $0, $0.path) }
        }

        // Empty the Trash first. Otherwise a run that also moves items there would delete them for
        // good, although they were promised to stay recoverable. Admin removals go last, together.
        let trash = units.filter { isInTrash($0.path) }
        let others = units.filter { !isInTrash($0.path) }
        return trash + others.filter { !$0.needsAdmin } + others.filter(\.needsAdmin)
    }

    private func removalMode(for unit: WorkUnit, options: ReclaimOptions) -> RemovalMode {
        // Never move Trash into the Trash.
        if isInTrash(unit.path) { return .delete }
        // A home path of an admin item is not removed as admin, so it follows the Trash setting.
        let item = unit.item
        let movesToTrash = item.requiresAdmin
            ? item.risk == .review && (options.trashReviewItems || item.alwaysMovesToTrash)
            : item.movesToTrash(trashReviewItems: options.trashReviewItems)
        return movesToTrash ? .trash : .delete
    }

    private func isInTrash(_ path: String) -> Bool {
        isInside(environment.homePath(".Trash"), path)
    }

    /// Paths in the home folder never go to `adminRemover`.
    private func isUnderHome(_ path: String) -> Bool {
        isInside(environment.homeDirectory, path)
    }

    /// Checks the path as given and as the disk spells it.
    private func isInside(_ root: String, _ path: String) -> Bool {
        let normalized = PathValidator.normalize(path)
        let rootKey = PathValidator.foldedKey(PathValidator.normalize(root))
        return [normalized, PathValidator.canonicalPath(of: normalized, environment: environment)]
            .compactMap { $0.map(PathValidator.foldedKey) }
            .contains { PathValidator.isSameOrInside($0, rootKey) }
    }

    private func inferredExpectedKind(itemID: String, path: String) -> FileEntryKind? {
        let normalized = PathValidator.normalize(path)
        if itemID == "user-logs" && normalized != PathValidator.normalize(environment.homePath("Library/Logs")) {
            return .file
        }
        if itemID == "downloads-installers" && (normalized as NSString).pathExtension.lowercased() == "dmg" {
            return .file
        }
        if itemID.hasPrefix(KnownCleanupKind.oldClaudeCodeVersions.rawValue) {
            return .file
        }
        if itemID == HomeDotCacheProbe.safeItemID || itemID == HomeDotCacheProbe.reviewItemID {
            return .directory
        }
        if let scope = pathValidator.allowedScopes.first(where: { $0.rootPath == normalized && $0.allowSelfAsContainer }) {
            _ = scope
            return .directory
        }
        return nil
    }

    // MARK: - Default System Handlers

    public static func defaultTrashHandler(_ url: URL) throws -> URL? {
        var resultingURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
        return resultingURL as URL?
    }

    /// Performs a one-off administrator-authorized removal via macOS's native authorization sheet
    /// (`osascript` `with administrator privileges`) without installing any privileged helper daemon.
    public static func defaultAdminRemover(_ validatedPaths: [String]) async -> AdminRemovalResult {
        guard !validatedPaths.isEmpty else { return .succeeded }

        let appleScriptCommand = appleScriptEscape(adminShellCommand(for: validatedPaths))
        let script = "do shell script \"\(appleScriptCommand)\" with administrator privileges"

        return await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]

            let stderrPipe = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = stderrPipe

            do {
                try process.run()
                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    return .succeeded
                }
                let errText = String(data: errData, encoding: .utf8) ?? ""
                if errText.contains("-128") || errText.localizedCaseInsensitiveContains("user canceled") {
                    return .cancelled
                }
                let trimmed = errText.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failed(trimmed.isEmpty ? "Authorization failed (exit \(process.terminationStatus))" : trimmed)
            } catch {
                return .failed(error.localizedDescription)
            }
        }.value
    }

    /// Stops at the first path that fails. Each folder is entered and compared with where it really is before
    /// anything in it is removed by name, so a link put in its place after the last check is refused. The paths are
    /// not resolved here, because that would accept such a link. They must not contain one to begin with.
    /// `-x` keeps `rm` off any volume mounted since the checks.
    static func adminShellCommand(for paths: [String]) -> String {
        paths.map { path in
            let folder = (path as NSString).deletingLastPathComponent
            let name = "./" + (path as NSString).lastPathComponent
            return "cd \(posixSingleQuote(folder)) && [ \"$(/bin/pwd -P)\" = \(posixSingleQuote(folder)) ]"
                + " && /bin/rm -rfx -- \(posixSingleQuote(name))"
        }.joined(separator: " && ")
    }

    static func posixSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }
}
