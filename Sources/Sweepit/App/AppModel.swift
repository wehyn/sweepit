import AppKit
import Foundation
import Observation
import SweepitCore

enum SelectionState: Equatable {
    case none
    case partial
    case all
}

@MainActor
@Observable
final class AppModel {
    /// Pages opened on top of the home page. Empty means home. Changed by `open(_:)` and `goBack()`.
    var pageStack: [PanelPage] = [] {
        didSet {
            guard oldValue != pageStack else { return }
            isGoingBack = pageStack.count < oldValue.count
            pageDidChange()
        }
    }
    /// Direction of the last page change, for its animation.
    private(set) var isGoingBack = false
    var isShowingCleanConfirmation = false

    var isScanning = false
    var completedProbes = 0
    var totalProbes = 0
    var lastScannedAt: Date?
    var scanDurationSeconds: TimeInterval = 0

    var isCleaning = false
    var cleanProgress: ReclaimProgress?
    var lastCleanSummary: ReclaimRunSummary?
    var isStoppingClean = false
    var runningAppConflicts: [RunningAppConflict] = []
    var operationHistory: [ReclaimRunSummary] = []

    var volume: VolumeSummary
    var fdaStatus: FullDiskAccessStatus
    var launchAtLoginState: LaunchAtLoginState
    var launchAtLoginError: String?

    var scanSnapshot: ScanSnapshot {
        didSet { diskReclaimIndex = DiskReclaimIndex(snapshot: scanSnapshot) }
    }
    /// Selected top-level items (used for leaf items without children).
    var selectedItemIDs: Set<String> = [] {
        didSet { if oldValue != selectedItemIDs { selectionDidChange() } }
    }
    /// Selected child IDs (used for expandable items that have `children`).
    var selectedChildIDs: Set<String> = [] {
        didSet { if oldValue != selectedChildIDs { selectionDidChange() } }
    }
    private var hasInitializedSelection = false

    var menuBarMetric: MenuBarMetric {
        didSet {
            settings.menuBarMetric = menuBarMetric
            updateMetricsPolling()
        }
    }

    var trashReviewItems: Bool {
        didSet { settings.trashReviewItems = trashReviewItems }
    }

    var dismissedFDABanner: Bool {
        didSet { settings.dismissedFDABanner = dismissedFDABanner }
    }

    // Live system health telemetry (Milestone 4).
    static let maxMetricsHistoryCount = 60
    var liveSnapshot: SystemMetricsSnapshot?
    var cpuHistory: [Double] = []
    var networkDownHistory: [Double] = []
    var networkUpHistory: [Double] = []
    var diskReadHistory: [Double] = []
    var diskWriteHistory: [Double] = []
    private(set) var isPanelVisible = false

    // Disk Map (Milestone 5). Read-only: it only inspects, reveals, or edits the Clean selection.
    // Mutated only by the methods in AppModel+DiskMap.swift.
    var diskMapRootPath: String
    var diskMapSnapshot: DiskMapSnapshot?
    var isScanningDiskMap = false
    /// Folder currently being scanned on demand after a drill-down, if any.
    var loadingDiskMapPath: String?
    /// Breadcrumb paths from the root to the folder being shown.
    var diskMapDrillStack: [String]
    var selectedDiskNode: DiskTreeNode?
    var hoveredDiskNode: DiskTreeNode?
    private(set) var diskReclaimIndex = DiskReclaimIndex.empty
    /// Subtrees scanned on drill-down, keyed by path; consulted before the root snapshot.
    var diskMapLoadedSubtrees: [String: DiskTreeNode] = [:]
    let diskMapScanner: DiskMapScanner
    var diskMapTask: Task<Void, Never>?
    var diskMapDrillTask: Task<Void, Never>?
    /// Background scans of folders one level below the one being shown, keyed by path.
    @ObservationIgnored var diskMapPrefetchTasks: [String: Task<DiskTreeNode?, Never>] = [:]

    // Apps (Milestone 6). State and actions live in AppModel+Apps.swift.
    let apps: AppsTabState
    // History, trend, growth notes, planner and low-space alert (Milestone 7). See AppModel+History.swift.
    let insights: InsightsState
    // Apps by memory and CPU. See AppModel+AppUsage.swift.
    let appUsage: AppUsageState

    var liveCPUPercent: Double? {
        liveSnapshot?.cpu.totalPercent
    }

    private enum MetricsPollingMode: Equatable {
        case paused
        case background
        case active
    }

    let settings: AppSettingsStore
    private let fdaChecker: FullDiskAccessChecker
    private let loginController: any LaunchAtLoginControlling
    private let scanEngine: ScanEngine
    let reclaimEngine: ReclaimEngine
    private let operationLogStore: OperationLogStore
    private let metricsMonitor: MetricsMonitor
    let runningBundleIDsProvider: @Sendable () -> Set<String>
    let runningAppNamesProvider: @Sendable () -> Set<String>
    private var scanTask: Task<Void, Never>?
    private var cleanTask: Task<Void, Never>?
    private var metricsTask: Task<Void, Never>?
    private var previewSampleTask: Task<Void, Never>?
    private var activePollingMode: MetricsPollingMode = .paused

    init(
        settings: AppSettingsStore = AppSettingsStore(),
        fdaChecker: FullDiskAccessChecker = FullDiskAccessChecker(),
        loginController: any LaunchAtLoginControlling = SystemLaunchAtLoginController(),
        scanEngine: ScanEngine? = nil,
        operationLogStore: OperationLogStore = OperationLogStore(),
        metricsMonitor: MetricsMonitor = MetricsMonitor(),
        diskMapScanner: DiskMapScanner = DiskMapScanner(),
        appInventoryScanner: AppInventoryScanner = AppInventoryScanner(),
        runningBundleIDsProvider: @escaping @Sendable () -> Set<String> = AppModel.liveRunningBundleIDs,
        runningAppNamesProvider: @escaping @Sendable () -> Set<String> = AppModel.liveRunningAppNames,
        reclaimEngine: ReclaimEngine? = nil,
        historyStore: HistoryStore = HistoryStore(),
        appUsageMonitor: AppUsageMonitor = AppUsageMonitor(),
        appQuitter: AppQuitter? = nil
    ) {
        self.settings = settings
        self.fdaChecker = fdaChecker
        self.loginController = loginController
        self.scanEngine = scanEngine ?? ScanEngine(
            probes: BuiltInProbes.all(projectFolders: { settings.projectArtifactFolders })
        )
        self.operationLogStore = operationLogStore
        self.metricsMonitor = metricsMonitor
        self.diskMapScanner = diskMapScanner
        self.apps = AppsTabState(scanner: appInventoryScanner)
        self.insights = InsightsState(historyStore: historyStore, settings: settings)
        self.appUsage = AppUsageState(monitor: appUsageMonitor, quitter: appQuitter ?? AppQuitter())
        self.runningBundleIDsProvider = runningBundleIDsProvider
        self.runningAppNamesProvider = runningAppNamesProvider
        self.reclaimEngine = reclaimEngine ?? ReclaimEngine(
            operationLog: operationLogStore,
            runningBundleIDsProvider: runningBundleIDsProvider,
            runningAppNamesProvider: runningAppNamesProvider,
            commandLinesProvider: PathsInUse.liveCommandLines
        )

        self.menuBarMetric = settings.menuBarMetric
        self.trashReviewItems = settings.trashReviewItems
        self.dismissedFDABanner = settings.dismissedFDABanner

        let initialDiskMapRoot = DiskTreeNode.standardizedPath(NSHomeDirectory())
        self.diskMapRootPath = initialDiskMapRoot
        self.diskMapDrillStack = [initialDiskMapRoot]

        self.volume = VolumeSummary.current() ?? VolumeSummary(
            name: "Macintosh HD",
            mountPath: "/",
            totalBytes: 0,
            availableBytes: 0
        )
        self.fdaStatus = fdaChecker.check()
        self.launchAtLoginState = loginController.currentState()
        self.scanSnapshot = ScanSnapshot(items: [], completedProbes: 0, totalProbes: 0, isComplete: false)
        self.operationHistory = (try? operationLogStore.loadRecent(limit: 100)) ?? []

        // Start lightweight background polling immediately if menu bar is configured to CPU load.
        updateMetricsPolling()
        loadHistory()
    }

    nonisolated static func liveRunningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    nonisolated static func liveRunningAppNames() -> Set<String> {
        var names = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            if let localizedName = app.localizedName, !localizedName.isEmpty {
                names.insert(localizedName)
            }
            if let execName = app.executableURL?.deletingPathExtension().lastPathComponent, !execName.isEmpty {
                names.insert(execName)
            }
        }
        return names
    }

    var reclaimableSafeBytes: Int64 { scanSnapshot.safeBytes }
    var reclaimableReviewBytes: Int64 { scanSnapshot.reviewBytes }
    var totalReclaimableBytes: Int64 { scanSnapshot.reclaimableBytes }

    /// Exact selected `ScanItem` slices (trimmed to only the checked children when partially selected).
    var selectedItems: [ScanItem] {
        scanSnapshot.items.compactMap { item -> ScanItem? in
            guard item.isSelectable else { return nil }
            if item.children.isEmpty {
                return selectedItemIDs.contains(item.id) ? item : nil
            }
            let pickedChildren = item.children.filter { selectedChildIDs.contains($0.id) }
            guard !pickedChildren.isEmpty else { return nil }
            let pickedBytes = pickedChildren.reduce(0) { $0 + $1.bytes }
            return ScanItem(
                id: item.id,
                title: item.title,
                subtitle: item.subtitle,
                risk: item.risk,
                category: item.category,
                bytes: pickedBytes,
                itemCount: pickedChildren.count,
                targetPaths: pickedChildren.map(\.path),
                children: pickedChildren,
                iconHint: item.iconHint,
                requiresAdmin: item.requiresAdmin,
                lastModified: item.lastModified,
                permissionErrorCount: item.permissionErrorCount,
                alwaysMovesToTrash: item.alwaysMovesToTrash,
                bundleIdentifierHint: item.bundleIdentifierHint
            )
        }
        .sorted { $0.bytes > $1.bytes }
    }

    /// Same size as `selectedItems`, without building and sorting them.
    var selectionTotals: SelectionTotals {
        scanSnapshot.selectionTotals(itemIDs: selectedItemIDs, childIDs: selectedChildIDs)
    }

    var selectedLeafCount: Int {
        selectedItems.reduce(0) { total, item in
            total + (item.children.isEmpty ? 1 : item.children.count)
        }
    }

    var isOnlySafeSelected: Bool {
        let safeItems = scanSnapshot.items(for: .safe).filter(\.isSelectable)
        let reviewItems = scanSnapshot.items(for: .review).filter(\.isSelectable)
        guard !safeItems.isEmpty else { return false }
        let allSafePicked = safeItems.allSatisfy { selectionState(for: $0) == .all }
        let noReviewPicked = reviewItems.allSatisfy { selectionState(for: $0) == .none }
        return allSafePicked && noReviewPicked
    }

    var shouldShowFDABanner: Bool {
        fdaStatus == .denied && !dismissedFDABanner
    }

    /// Menu bar readout for the selected size, also previewed in Settings.
    var selectedSizeLabel: String {
        let bytes = selectionTotals.bytes
        if bytes > 0 { return ByteFormatting.compactMenuBar(from: bytes) }
        return isScanning && totalReclaimableBytes == 0 ? "…" : "0 GB"
    }

    var menuBarLabel: String {
        switch menuBarMetric {
        case .freeSpace:
            ByteFormatting.compactMenuBar(from: volume.availableBytes)
        case .reclaimable:
            selectedSizeLabel
        case .cpuLoad:
            if let cpu = liveCPUPercent {
                "\(Int(cpu.rounded()))%"
            } else {
                "—%"
            }
        }
    }

    var menuBarFillFraction: Double {
        switch menuBarMetric {
        case .freeSpace:
            return volume.usedFraction
        case .reclaimable:
            guard volume.totalBytes > 0 else { return 0 }
            return min(1, Double(selectionTotals.bytes) / Double(volume.totalBytes))
        case .cpuLoad:
            return min(1, max(0, (liveCPUPercent ?? 0) / 100))
        }
    }

    var scanStatusText: String {
        if isCleaning {
            return "Cleaning…"
        }
        if isScanning {
            if totalProbes > 0 {
                return "Scanning \(completedProbes)/\(totalProbes)…"
            }
            return "Scanning…"
        }
        guard let lastScannedAt else {
            return "Ready to scan"
        }
        let elapsed = Date().timeIntervalSince(lastScannedAt)
        if elapsed < 60 {
            return "Scanned just now"
        }
        let minutes = Int(elapsed / 60)
        return "Scanned \(minutes)m ago"
    }

    func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
        updateMetricsPolling()
        updateAppUsagePolling()
    }

    func refreshLiveMetricsNow() {
        previewSampleTask?.cancel()
        let monitor = metricsMonitor
        previewSampleTask = Task { [weak self] in
            let snapshot = await monitor.sampleOnce(warmup: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.ingestLiveSnapshot(snapshot)
        }
    }

    /// Settings previews the CPU menu bar readout, which needs one sample when nothing is polling.
    func fetchOneShotLivePreviewIfNeeded() {
        guard liveSnapshot == nil, activePollingMode == .paused else { return }
        previewSampleTask?.cancel()
        let monitor = metricsMonitor
        previewSampleTask = Task { [weak self] in
            let snapshot = await monitor.sampleOnce(warmup: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            self.ingestLiveSnapshot(snapshot)
        }
    }

    func updateMetricsPolling() {
        let desired: MetricsPollingMode
        if isPanelVisible && page == .macStatus {
            desired = .active
        } else if menuBarMetric == .cpuLoad {
            desired = .background
        } else {
            desired = .paused
        }

        guard desired != activePollingMode else { return }

        metricsTask?.cancel()
        metricsTask = nil
        activePollingMode = desired

        guard desired != .paused else { return }

        let interval: Duration = desired == .active ? .milliseconds(1500) : .milliseconds(3000)
        let warmup: Duration = liveSnapshot == nil ? .milliseconds(250) : .milliseconds(150)
        let monitor = metricsMonitor

        metricsTask = Task { [weak self] in
            for await snapshot in monitor.snapshots(interval: interval, initialWarmup: warmup) {
                guard !Task.isCancelled, let self else { return }
                self.ingestLiveSnapshot(snapshot)
            }
        }
    }

    private func ingestLiveSnapshot(_ snapshot: SystemMetricsSnapshot) {
        liveSnapshot = snapshot
        let cap = Self.maxMetricsHistoryCount
        cpuHistory = MetricsMath.appendRolling(snapshot.cpu.totalPercent, to: cpuHistory, maxCount: cap)
        networkDownHistory = MetricsMath.appendRolling(snapshot.network.downloadBytesPerSec, to: networkDownHistory, maxCount: cap)
        networkUpHistory = MetricsMath.appendRolling(snapshot.network.uploadBytesPerSec, to: networkUpHistory, maxCount: cap)
        diskReadHistory = MetricsMath.appendRolling(snapshot.diskIO.readBytesPerSec, to: diskReadHistory, maxCount: cap)
        diskWriteHistory = MetricsMath.appendRolling(snapshot.diskIO.writeBytesPerSec, to: diskWriteHistory, maxCount: cap)
    }

    func startScanIfNeeded() {
        if lastScannedAt == nil && !isScanning {
            refreshStatus()
        }
    }

    func refreshStatus() {
        scanTask?.cancel()
        volume = VolumeSummary.current() ?? volume
        checkLowSpaceAlert()
        fdaStatus = fdaChecker.check()
        launchAtLoginState = loginController.currentState()

        isScanning = true
        completedProbes = 0

        let engine = scanEngine
        scanTask = Task {
            for await snapshot in engine.scanStream() {
                if Task.isCancelled { return }
                self.scanSnapshot = snapshot
                self.completedProbes = snapshot.completedProbes
                self.totalProbes = snapshot.totalProbes
                self.scanDurationSeconds = snapshot.durationSeconds

                if !self.hasInitializedSelection {
                    for item in snapshot.items where item.risk == .safe && item.isSelectable {
                        self.selectAll(of: item)
                    }
                    if snapshot.isComplete {
                        self.hasInitializedSelection = true
                    }
                } else if snapshot.isComplete {
                    // Partial snapshots miss items that are still being scanned, so pruning
                    // against them would untick everything on each rescan.
                    let validLeafIDs = Set(snapshot.items.filter { $0.isSelectable && $0.children.isEmpty }.map(\.id))
                    let validChildIDs = Set(snapshot.items.filter(\.isSelectable).flatMap { $0.children.map(\.id) })
                    self.selectedItemIDs.formIntersection(validLeafIDs)
                    self.selectedChildIDs.formIntersection(validChildIDs)
                }

                if snapshot.isComplete {
                    self.lastScannedAt = snapshot.scannedAt
                    self.isScanning = false
                    self.recordCompletedScan(snapshot)
                }
            }
            if !Task.isCancelled {
                self.isScanning = false
            }
        }
    }

    // MARK: - Reclaim Execution & Operation Log

    func openCleanConfirmation() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        let runningIDs = runningBundleIDsProvider()
        let runningNames = runningAppNamesProvider()
        runningAppConflicts = reclaimEngine.runningAppDetector.detectConflicts(
            for: items,
            runningBundleIDs: runningIDs,
            runningAppNames: runningNames,
            commandLines: PathsInUse.liveCommandLines()
        )
        isShowingCleanConfirmation = true
    }

    func executeClean() {
        let itemsToClean = selectedItems
        guard !isCleaning, !itemsToClean.isEmpty else { return }

        isCleaning = true
        isShowingCleanConfirmation = false
        isStoppingClean = false
        lastCleanSummary = nil
        pageStack = []
        cleanProgress = ReclaimProgress(
            completedTargets: 0,
            totalTargets: max(1, selectedLeafCount),
            currentItemTitle: itemsToClean.first?.title ?? "",
            bytesFreedSoFar: 0
        )

        let engine = reclaimEngine(for: itemsToClean)
        let options = ReclaimOptions(
            trashReviewItems: trashReviewItems,
            skipRunningApps: true
        )

        cleanTask = Task { [weak self] in
            let summary = await engine.reclaim(
                items: itemsToClean,
                options: options,
                onProgress: { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.cleanProgress = progress
                    }
                }
            )

            guard let self else { return }
            self.isCleaning = false
            self.cleanProgress = nil
            self.lastCleanSummary = summary
            self.cleanTask = nil
            self.isStoppingClean = false
            self.reloadOperationHistory()
            self.refreshStatus()
        }
    }

    /// Stops after the file being removed now. Everything already removed stays removed; the rest is
    /// logged as skipped.
    func stopCleaning() {
        guard isCleaning, apps.pendingAction == nil, cleanTask != nil, !isStoppingClean else { return }
        isStoppingClean = true
        cleanTask?.cancel()
    }

    func dismissCleanSummary() {
        lastCleanSummary = nil
    }

    func reloadOperationHistory() {
        operationHistory = (try? operationLogStore.loadRecent(limit: 100)) ?? []
    }

    func openOperationLog() {
        reloadOperationHistory()
        open(.activity)
    }

    func clearOperationLog() {
        try? operationLogStore.clear()
        reloadOperationHistory()
    }

    var operationLogFileExists: Bool {
        FileManager.default.fileExists(atPath: operationLogStore.fileURL.path)
    }

    func revealOperationLogInFinder() {
        if operationLogFileExists {
            NSWorkspace.shared.activateFileViewerSelecting([operationLogStore.fileURL])
        } else {
            let dir = operationLogStore.fileURL.deletingLastPathComponent()
            NSWorkspace.shared.activateFileViewerSelecting([dir])
        }
    }

    // MARK: - Selection

    func selectionState(for item: ScanItem) -> SelectionState {
        guard item.isSelectable else { return .none }
        if item.children.isEmpty {
            return selectedItemIDs.contains(item.id) ? .all : .none
        }
        let count = item.children.count { selectedChildIDs.contains($0.id) }
        if count == 0 { return .none }
        if count == item.children.count { return .all }
        return .partial
    }

    func selectedBytes(for item: ScanItem) -> Int64 {
        if item.children.isEmpty {
            return selectedItemIDs.contains(item.id) ? item.bytes : 0
        }
        return item.children
            .filter { selectedChildIDs.contains($0.id) }
            .reduce(0) { $0 + $1.bytes }
    }

    func toggleSelection(for item: ScanItem) {
        guard item.isSelectable else { return }
        hasInitializedSelection = true
        if selectionState(for: item) == .all {
            deselectAll(of: item)
        } else {
            selectAll(of: item)
        }
    }

    func toggleChildSelection(_ child: ScanChildItem) {
        hasInitializedSelection = true
        if selectedChildIDs.contains(child.id) {
            selectedChildIDs.remove(child.id)
        } else {
            selectedChildIDs.insert(child.id)
        }
    }

    func isAllSelected(in risk: RiskTier) -> Bool {
        let items = scanSnapshot.items(for: risk).filter(\.isSelectable)
        guard !items.isEmpty else { return false }
        return items.allSatisfy { selectionState(for: $0) == .all }
    }

    func toggleAll(in risk: RiskTier) {
        hasInitializedSelection = true
        let items = scanSnapshot.items(for: risk).filter(\.isSelectable)
        let shouldDeselect = isAllSelected(in: risk)
        for item in items {
            if shouldDeselect {
                deselectAll(of: item)
            } else {
                selectAll(of: item)
            }
        }
    }

    func toggleSafeVsAllPreset() {
        hasInitializedSelection = true
        let safeItems = scanSnapshot.items(for: .safe).filter(\.isSelectable)
        let reviewItems = scanSnapshot.items(for: .review).filter(\.isSelectable)

        if isOnlySafeSelected {
            for item in safeItems + reviewItems { selectAll(of: item) }
        } else {
            for item in safeItems { selectAll(of: item) }
            for item in reviewItems { deselectAll(of: item) }
        }
    }

    func revealPathInFinder(_ path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealInFinder(_ item: ScanItem) {
        if item.children.isEmpty, let firstPath = item.targetPaths.first {
            revealPathInFinder(firstPath)
        } else if let firstChildPath = item.children.first?.path {
            // Reveal the parent folder containing the cache children.
            let parent = (firstChildPath as NSString).deletingLastPathComponent
            revealPathInFinder(parent)
        }
    }

    func recheckFullDiskAccess() {
        fdaStatus = fdaChecker.check()
        if fdaStatus == .granted {
            dismissedFDABanner = false
            refreshStatus()
        }
    }

    var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(FullDiskAccessChecker.systemSettingsURL)
    }

    func revealAppBundleInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            try loginController.setEnabled(enabled)
            launchAtLoginState = loginController.currentState()
        } catch {
            launchAtLoginError = error.localizedDescription
        }
    }

    private func selectAll(of item: ScanItem) {
        if item.children.isEmpty {
            selectedItemIDs.insert(item.id)
        } else {
            for child in item.children {
                selectedChildIDs.insert(child.id)
            }
        }
    }

    private func deselectAll(of item: ScanItem) {
        if item.children.isEmpty {
            selectedItemIDs.remove(item.id)
        } else {
            for child in item.children {
                selectedChildIDs.remove(child.id)
            }
        }
    }
}
