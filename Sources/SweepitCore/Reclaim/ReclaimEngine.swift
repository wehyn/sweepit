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
        let itemID: String
        let itemTitle: String
        let path: String
        let risk: RiskTier
        let requiresAdmin: Bool
        let alwaysTrash: Bool
        let runningBundleID: String?
        let expectedKind: FileEntryKind?
    }

    public let environment: ProbeEnvironment
    public let pathValidator: PathValidator
    public let walker: DirectoryWalker
    public let runningAppDetector: RunningAppDetector
    public let operationLog: OperationLogStore?

    private let runningBundleIDsProvider: RunningBundleIDsProvider
    private let runningAppNamesProvider: RunningAppNamesProvider
    private let commandLinesProvider: CommandLinesProvider
    private let trashHandler: TrashHandler
    private let adminRemover: AdminRemover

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
        ReclaimEngine(
            environment: environment,
            pathValidator: validator,
            walker: walker,
            runningAppDetector: runningAppDetector,
            operationLog: operationLog,
            runningBundleIDsProvider: runningBundleIDsProvider,
            runningAppNamesProvider: runningAppNamesProvider,
            commandLinesProvider: commandLinesProvider,
            trashHandler: trashHandler,
            adminRemover: adminRemover
        )
    }

    /// Executes a validated reclaim run over the selected `ScanItem`s.
    public func reclaim(
        items: [ScanItem],
        options: ReclaimOptions = ReclaimOptions(),
        expectedKindsByPath: [String: FileEntryKind] = [:],
        onProgress: (@Sendable (ReclaimProgress) -> Void)? = nil
    ) async -> ReclaimRunSummary {
        let startedAt = Date()
        let runningBundleIDs = runningBundleIDsProvider()
        let runningAppNames = runningAppNamesProvider()
        let commandLines = options.skipPathsInUse ? commandLinesProvider() : []
        let workUnits = buildWorkUnits(
            from: items,
            runningBundleIDs: runningBundleIDs,
            runningAppNames: runningAppNames,
            expectedKindsByPath: expectedKindsByPath
        )

        var outcomes: [ReclaimTargetOutcome] = []
        outcomes.reserveCapacity(workUnits.count)

        var bytesFreedSoFar: Int64 = 0
        let totalTargets = workUnits.count

        for (index, unit) in workUnits.enumerated() {
            onProgress?(
                ReclaimProgress(
                    completedTargets: index,
                    totalTargets: totalTargets,
                    currentItemTitle: unit.itemTitle,
                    bytesFreedSoFar: bytesFreedSoFar
                )
            )

            if Task.isCancelled {
                outcomes.append(
                    ReclaimTargetOutcome(
                        itemID: unit.itemID,
                        itemTitle: unit.itemTitle,
                        path: unit.path,
                        risk: unit.risk,
                        disposition: .skipped,
                        bytesFreed: 0,
                        reason: "Cancelled"
                    )
                )
                continue
            }

            // Never touch `.manual` items even if a caller passes one in.
            if unit.risk == .manual {
                outcomes.append(
                    ReclaimTargetOutcome(
                        itemID: unit.itemID,
                        itemTitle: unit.itemTitle,
                        path: unit.path,
                        risk: unit.risk,
                        disposition: .skipped,
                        bytesFreed: 0,
                        reason: "Managed by macOS — not removed by Sweepit"
                    )
                )
                continue
            }

            // Skip active app caches cleanly when requested.
            if options.skipRunningApps, let bundleID = unit.runningBundleID {
                outcomes.append(
                    ReclaimTargetOutcome(
                        itemID: unit.itemID,
                        itemTitle: unit.itemTitle,
                        path: unit.path,
                        risk: unit.risk,
                        disposition: .skipped,
                        bytesFreed: 0,
                        reason: "Skipped because \(bundleID) is currently running"
                    )
                )
                continue
            }

            if PathsInUse.contains(unit.path, commandLines: commandLines) {
                outcomes.append(
                    ReclaimTargetOutcome(
                        itemID: unit.itemID,
                        itemTitle: unit.itemTitle,
                        path: unit.path,
                        risk: unit.risk,
                        disposition: .skipped,
                        bytesFreed: 0,
                        reason: "Skipped because \(PathsInUse.processLabel) is currently running"
                    )
                )
                continue
            }

            let movesToTrash = unit.risk == .review && (options.trashReviewItems || unit.alwaysTrash)
            let mode: RemovalMode = movesToTrash ? .trash : .delete
            let outcome = await executeValidatedTarget(unit: unit, mode: mode)
            bytesFreedSoFar += outcome.bytesFreed
            outcomes.append(outcome)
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

    /// The single validated removal path through which every target must pass.
    private func executeValidatedTarget(
        unit: WorkUnit,
        mode: RemovalMode
    ) async -> ReclaimTargetOutcome {
        let validated: ValidatedTarget
        do {
            validated = try pathValidator.validate(unit.path, expectedKind: unit.expectedKind)
        } catch PathValidationError.itemNotFound {
            return ReclaimTargetOutcome(
                itemID: unit.itemID,
                itemTitle: unit.itemTitle,
                path: unit.path,
                risk: unit.risk,
                disposition: .skipped,
                bytesFreed: 0,
                reason: "Already removed or missing"
            )
        } catch {
            return ReclaimTargetOutcome(
                itemID: unit.itemID,
                itemTitle: unit.itemTitle,
                path: unit.path,
                risk: unit.risk,
                disposition: .failed,
                bytesFreed: 0,
                reason: error.localizedDescription
            )
        }

        let needsAdmin = requiresAdminElevation(unit: unit, validatedPath: validated.path)

        if validated.preserveContainer && validated.kind == .directory {
            return await clearContainerContents(
                container: validated,
                unit: unit,
                mode: mode,
                needsAdmin: needsAdmin
            )
        }

        let measuredBytes = (try? walker.measure(at: validated.path).allocatedBytes) ?? 0

        if needsAdmin {
            return await executeAdminRemoval(
                validatedPaths: [validated.path],
                measuredBytes: measuredBytes,
                unit: unit,
                reportPath: validated.path
            )
        }

        do {
            let disposition = try mutateSingleValidatedEntry(at: validated.path, mode: mode)
            return ReclaimTargetOutcome(
                itemID: unit.itemID,
                itemTitle: unit.itemTitle,
                path: validated.path,
                risk: unit.risk,
                disposition: disposition,
                bytesFreed: measuredBytes
            )
        } catch {
            return ReclaimTargetOutcome(
                itemID: unit.itemID,
                itemTitle: unit.itemTitle,
                path: validated.path,
                risk: unit.risk,
                disposition: .failed,
                bytesFreed: 0,
                reason: error.localizedDescription
            )
        }
    }

    private func clearContainerContents(
        container: ValidatedTarget,
        unit: WorkUnit,
        mode: RemovalMode,
        needsAdmin: Bool
    ) async -> ReclaimTargetOutcome {
        let entries: [String]
        do {
            entries = try FileManager.default.contentsOfDirectory(atPath: container.path)
        } catch {
            return ReclaimTargetOutcome(
                itemID: unit.itemID,
                itemTitle: unit.itemTitle,
                path: container.path,
                risk: unit.risk,
                disposition: .failed,
                bytesFreed: 0,
                reason: error.localizedDescription
            )
        }

        guard !entries.isEmpty else {
            return ReclaimTargetOutcome(
                itemID: unit.itemID,
                itemTitle: unit.itemTitle,
                path: container.path,
                risk: unit.risk,
                disposition: .skipped,
                bytesFreed: 0,
                reason: "Already empty"
            )
        }

        if needsAdmin {
            var validatedChildren: [String] = []
            var totalBytes: Int64 = 0
            var rejectedReasons: [String] = []

            for name in entries {
                let childPath = container.path == "/" ? "/\(name)" : "\(container.path)/\(name)"
                do {
                    let childValidated = try pathValidator.validate(childPath)
                    let childBytes = (try? walker.measure(at: childValidated.path).allocatedBytes) ?? 0
                    validatedChildren.append(childValidated.path)
                    totalBytes += childBytes
                } catch PathValidationError.itemNotFound {
                    continue
                } catch {
                    rejectedReasons.append(error.localizedDescription)
                }
            }

            if validatedChildren.isEmpty {
                return ReclaimTargetOutcome(
                    itemID: unit.itemID,
                    itemTitle: unit.itemTitle,
                    path: container.path,
                    risk: unit.risk,
                    disposition: rejectedReasons.isEmpty ? .skipped : .failed,
                    bytesFreed: 0,
                    reason: rejectedReasons.first ?? "Already empty"
                )
            }

            return await executeAdminRemoval(
                validatedPaths: validatedChildren,
                measuredBytes: totalBytes,
                unit: unit,
                reportPath: container.path
            )
        }

        var freedBytes: Int64 = 0
        var removedCount = 0
        var lastDisposition: ReclaimDisposition = (mode == .trash) ? .trashed : .deleted
        var failures: [String] = []
        var skippedCount = 0

        for name in entries {
            if Task.isCancelled { break }
            let childPath = container.path == "/" ? "/\(name)" : "\(container.path)/\(name)"
            do {
                let childValidated = try pathValidator.validate(childPath)
                let childBytes = (try? walker.measure(at: childValidated.path).allocatedBytes) ?? 0
                lastDisposition = try mutateSingleValidatedEntry(at: childValidated.path, mode: mode)
                freedBytes += childBytes
                removedCount += 1
            } catch PathValidationError.itemNotFound {
                skippedCount += 1
            } catch {
                failures.append(error.localizedDescription)
            }
        }

        if removedCount > 0 {
            let note: String? = failures.isEmpty ? nil : "\(failures.count) item(s) could not be removed"
            return ReclaimTargetOutcome(
                itemID: unit.itemID,
                itemTitle: unit.itemTitle,
                path: container.path,
                risk: unit.risk,
                disposition: lastDisposition,
                bytesFreed: freedBytes,
                reason: note
            )
        }

        if !failures.isEmpty {
            return ReclaimTargetOutcome(
                itemID: unit.itemID,
                itemTitle: unit.itemTitle,
                path: container.path,
                risk: unit.risk,
                disposition: .failed,
                bytesFreed: 0,
                reason: failures[0]
            )
        }

        return ReclaimTargetOutcome(
            itemID: unit.itemID,
            itemTitle: unit.itemTitle,
            path: container.path,
            risk: unit.risk,
            disposition: .skipped,
            bytesFreed: 0,
            reason: skippedCount > 0 ? "Already removed" : "Already empty"
        )
    }

    private func mutateSingleValidatedEntry(
        at validatedPath: String,
        mode: RemovalMode
    ) throws -> ReclaimDisposition {
        switch mode {
        case .trash:
            _ = try trashHandler(URL(fileURLWithPath: validatedPath))
            return .trashed
        case .delete:
            try FileManager.default.removeItem(atPath: validatedPath)
            return .deleted
        }
    }

    private func executeAdminRemoval(
        validatedPaths: [String],
        measuredBytes: Int64,
        unit: WorkUnit,
        reportPath: String
    ) async -> ReclaimTargetOutcome {
        let result = await adminRemover(validatedPaths)
        switch result {
        case .succeeded:
            return ReclaimTargetOutcome(
                itemID: unit.itemID,
                itemTitle: unit.itemTitle,
                path: reportPath,
                risk: unit.risk,
                disposition: .deleted,
                bytesFreed: measuredBytes
            )
        case .cancelled:
            return ReclaimTargetOutcome(
                itemID: unit.itemID,
                itemTitle: unit.itemTitle,
                path: reportPath,
                risk: unit.risk,
                disposition: .skipped,
                bytesFreed: 0,
                reason: "Skipped — administrator authorization was cancelled"
            )
        case .failed(let message):
            return ReclaimTargetOutcome(
                itemID: unit.itemID,
                itemTitle: unit.itemTitle,
                path: reportPath,
                risk: unit.risk,
                disposition: .failed,
                bytesFreed: 0,
                reason: message.isEmpty ? "Administrator removal failed" : message
            )
        }
    }

    // MARK: - Work Unit Expansion

    private func buildWorkUnits(
        from items: [ScanItem],
        runningBundleIDs: Set<String>,
        runningAppNames: Set<String>,
        expectedKindsByPath: [String: FileEntryKind]
    ) -> [WorkUnit] {
        var units: [WorkUnit] = []

        for item in items {
            if !item.children.isEmpty {
                for child in item.children {
                    let runningID = runningAppDetector.runningBundleID(
                        for: child,
                        in: item,
                        runningBundleIDs: runningBundleIDs,
                        runningAppNames: runningAppNames
                    )
                    let expected = expectedKindsByPath[child.path]
                        ?? expectedKindsByPath[PathValidator.normalize(child.path)]
                        ?? inferredExpectedKind(itemID: item.id, path: child.path)
                    units.append(
                        WorkUnit(
                            itemID: child.id,
                            itemTitle: child.title,
                            path: child.path,
                            risk: item.risk,
                            requiresAdmin: item.requiresAdmin,
                            alwaysTrash: item.alwaysMovesToTrash,
                            runningBundleID: runningID,
                            expectedKind: expected
                        )
                    )
                }
            } else {
                let runningID = runningAppDetector.runningBundleID(
                    for: item,
                    runningBundleIDs: runningBundleIDs,
                    runningAppNames: runningAppNames
                )
                for path in item.targetPaths {
                    let expected = expectedKindsByPath[path]
                        ?? expectedKindsByPath[PathValidator.normalize(path)]
                        ?? inferredExpectedKind(itemID: item.id, path: path)
                    units.append(
                        WorkUnit(
                            itemID: item.id,
                            itemTitle: item.title,
                            path: path,
                            risk: item.risk,
                            requiresAdmin: item.requiresAdmin,
                            alwaysTrash: item.alwaysMovesToTrash,
                            runningBundleID: runningID,
                            expectedKind: expected
                        )
                    )
                }
            }
        }

        // Empty the Trash first. Otherwise a run that also moves items there would delete them for
        // good, although they were promised to stay recoverable.
        let trashPath = PathValidator.normalize(environment.homePath(".Trash"))
        func isInTrash(_ unit: WorkUnit) -> Bool {
            let path = PathValidator.normalize(unit.path)
            return path == trashPath || path.hasPrefix(trashPath + "/")
        }
        return units.filter(isInTrash) + units.filter { !isInTrash($0) }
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

    private func requiresAdminElevation(unit: WorkUnit, validatedPath: String) -> Bool {
        guard unit.requiresAdmin else { return false }
        let home = PathValidator.normalize(environment.homeDirectory)
        let isUnderHome = validatedPath == home || validatedPath.hasPrefix(home + "/")
        if isUnderHome {
            return !FileManager.default.isWritableFile(atPath: validatedPath)
        }
        return true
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

        let escapedArgs = validatedPaths.map { posixSingleQuote($0) }.joined(separator: " ")
        let shellCommand = "/bin/rm -rf -- \(escapedArgs)"
        let appleScriptCommand = appleScriptEscape(shellCommand)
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
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    return .succeeded
                }
                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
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
