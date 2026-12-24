import Foundation
import Observation
import SweepitCore

/// A cache clear or uninstall waiting in the confirmation sheet.
struct PendingAppAction: Identifiable, Equatable {
    let action: AppAction
    let app: InstalledApp

    var id: String { "\(action.rawValue)::\(app.id)" }
}

/// Result of the last app action, shown as a banner above the list.
struct AppActionResult: Equatable {
    let action: AppAction
    let appName: String
    let summary: ReclaimRunSummary
}

/// Observable state for Explore → Apps. Mutated only by the `AppModel` methods below.
@MainActor
@Observable
final class AppsTabState {
    var snapshot: AppInventorySnapshot?
    var isScanning = false
    var sizedCount = 0
    var totalCount = 0
    var expandedAppIDs: Set<String> = []
    var runningBundleIDs: Set<String> = []
    var runningExecutablePaths: [String] = []
    var pendingAction: PendingAppAction?
    /// Leftover paths the user unticked in the uninstall preview.
    var deselectedPaths: Set<String> = []
    var lastResult: AppActionResult?

    let scanner: AppInventoryScanner
    let executablePathsProvider: @Sendable () -> [String]
    @ObservationIgnored var scanTask: Task<Void, Never>?
    @ObservationIgnored var actionTask: Task<Void, Never>?
    /// Actions finished while a scan was running; re-applied to that scan's later snapshots.
    @ObservationIgnored var summariesDuringScan: [ReclaimRunSummary] = []

    init(
        scanner: AppInventoryScanner,
        executablePathsProvider: @escaping @Sendable () -> [String] = PathsInUse.liveExecutablePaths
    ) {
        self.scanner = scanner
        self.executablePathsProvider = executablePathsProvider
    }
}

// MARK: - Apps (Explore)

extension AppModel {
    var isShowingApps: Bool {
        page == .applications
    }

    /// Starts the inventory the first time the Apps subtab is shown.
    func startAppsInventoryIfNeeded() {
        guard isShowingApps else { return }
        refreshRunningApps()
        if apps.snapshot == nil && !apps.isScanning {
            scanAppsInventory()
        }
    }

    /// Scans off the main actor. On a rescan the previous list stays until the new one is complete.
    func scanAppsInventory() {
        apps.scanTask?.cancel()
        apps.isScanning = true
        apps.sizedCount = 0
        apps.summariesDuringScan = []
        refreshRunningApps()

        let isRescan = apps.snapshot != nil
        let stream = apps.scanner.scanStream()
        apps.scanTask = Task { [weak self] in
            for await snapshot in stream {
                guard !Task.isCancelled, let self else { return }
                self.apps.sizedCount = snapshot.sizedCount
                self.apps.totalCount = snapshot.totalCount
                if snapshot.isComplete || !isRescan {
                    self.apps.snapshot = self.apps.summariesDuringScan.reduce(snapshot) { $0.applying($1) }
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.apps.isScanning = false
        }
    }

    func refreshRunningApps() {
        apps.runningBundleIDs = runningBundleIDsProvider()
        // Takes a few milliseconds, so it can run on the main actor.
        apps.runningExecutablePaths = apps.executablePathsProvider()
    }

    func isAppExpanded(_ app: InstalledApp) -> Bool {
        apps.expandedAppIDs.contains(app.id)
    }

    func toggleAppExpanded(_ app: InstalledApp) {
        if apps.expandedAppIDs.remove(app.id) == nil {
            refreshRunningApps()
            apps.expandedAppIDs.insert(app.id)
        }
    }

    func isAppRunning(_ app: InstalledApp) -> Bool {
        AppActionPlanner.runningBundleID(
            for: app,
            runningBundleIDs: apps.runningBundleIDs,
            detector: reclaimEngine.runningAppDetector
        ) != nil
    }

    func appActionBlock(_ action: AppAction, for app: InstalledApp) -> AppActionBlock? {
        AppActionPlanner.block(
            for: action,
            app: app,
            runningBundleIDs: apps.runningBundleIDs,
            runningExecutablePaths: apps.runningExecutablePaths,
            detector: reclaimEngine.runningAppDetector
        )
    }

    /// Opens the confirmation sheet, or expands the row to show why the action is blocked.
    func requestAppAction(_ action: AppAction, for app: InstalledApp) {
        guard !isCleaning, app.isSized else { return }
        refreshRunningApps()
        if appActionBlock(action, for: app) != nil {
            apps.expandedAppIDs.insert(app.id)
            return
        }
        apps.deselectedPaths = []
        apps.pendingAction = PendingAppAction(action: action, app: app)
    }

    /// Exactly what the engine will be given for the pending action.
    var pendingAppActionItem: ScanItem? {
        guard let pending = apps.pendingAction else { return nil }
        switch pending.action {
        case .clearCache:
            return AppActionPlanner.cacheClearItem(for: pending.app)
        case .uninstall:
            return AppActionPlanner.uninstallItem(for: pending.app, deselectedPaths: apps.deselectedPaths)
        }
    }

    /// Every path the uninstall preview lists, ticked or not.
    var pendingUninstallCandidates: [ScanChildItem] {
        guard let pending = apps.pendingAction, pending.action == .uninstall else { return [] }
        return AppActionPlanner.uninstallItem(for: pending.app).children
    }

    func toggleUninstallPath(_ child: ScanChildItem) {
        guard let pending = apps.pendingAction, child.path != pending.app.bundlePath, !isCleaning else { return }
        if apps.deselectedPaths.remove(child.path) == nil {
            apps.deselectedPaths.insert(child.path)
        }
    }

    func cancelPendingAppAction() {
        guard !isCleaning else { return }
        apps.pendingAction = nil
    }

    /// Runs the pending action through the shared `ReclaimEngine` with a validator that allows only
    /// this app's planned paths. Uninstall always moves to the Trash, whatever the Clean setting.
    func confirmPendingAppAction() {
        guard !isCleaning, let pending = apps.pendingAction, let item = pendingAppActionItem else { return }
        refreshRunningApps()
        if appActionBlock(pending.action, for: pending.app) != nil {
            apps.pendingAction = nil
            apps.expandedAppIDs.insert(pending.app.id)
            return
        }

        isCleaning = true
        cleanProgress = ReclaimProgress(
            completedTargets: 0,
            totalTargets: max(1, item.children.count),
            currentItemTitle: item.title,
            bytesFreedSoFar: 0
        )

        let validator = AppActionPlanner.validator(for: item, environment: reclaimEngine.environment)
        let engine = reclaimEngine.replacingPathValidator(validator)
        let expectedKinds = AppActionPlanner.expectedKinds(for: item, app: pending.app)
        let options = ReclaimOptions(trashReviewItems: true, skipRunningApps: true, skipPathsInUse: false)

        apps.actionTask = Task { [weak self] in
            let summary = await engine.reclaim(
                items: [item],
                options: options,
                expectedKindsByPath: expectedKinds,
                onProgress: { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.cleanProgress = progress
                    }
                }
            )
            guard let self else { return }
            self.isCleaning = false
            self.cleanProgress = nil
            self.apps.pendingAction = nil
            self.apps.snapshot = self.apps.snapshot?.applying(summary)
            if self.apps.isScanning {
                self.apps.summariesDuringScan.append(summary)
            }
            self.apps.lastResult = AppActionResult(
                action: pending.action,
                appName: pending.app.displayName,
                summary: summary
            )
            self.reloadOperationHistory()
            // Clean tab totals include app caches, so refresh them too.
            self.refreshStatus()
        }
    }

    func dismissAppActionResult() {
        apps.lastResult = nil
    }
}
