import AppKit
import Foundation
import Observation
import SweepitCore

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
    /// The clean waiting in the confirmation dialog, which is open while this is set.
    var cleanPlan: CleanPlan?

    var isScanning = false
    var completedProbes = 0
    var totalProbes = 0
    var lastScannedAt: Date?
    var scanDurationSeconds: TimeInterval = 0

    var isCleaning = false {
        didSet { UpdateManager.shared.gate.cleaning = isCleaning }
    }
    var cleanProgress: ReclaimProgress?
    var lastCleanSummary: ReclaimRunSummary?
    var isStoppingClean = false
    var operationHistory: [ReclaimRunSummary] = [] {
        didSet { rebuildFreeSpaceTrend() }
    }

    var volume: VolumeSummary
    var fdaStatus: FullDiskAccessStatus
    var launchAtLoginState: LaunchAtLoginState
    var launchAtLoginError: String?

    var scanSnapshot: ScanSnapshot {
        didSet { diskReclaimIndex = DiskReclaimIndex(snapshot: scanSnapshot) }
    }
    private var selection = CleanSelection()
    /// Selected top-level items (used for leaf items without children).
    var selectedItemIDs: Set<String> { selection.itemIDs }
    /// Selected child IDs (used for expandable items that have `children`).
    var selectedChildIDs: Set<String> { selection.childIDs }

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
    /// The full snapshot used by the Mac status page. RAM and CPU menu-bar modes use the lighter
    /// `liveMemoryMetrics` and `liveCPUPercent` readings while the panel is closed.
    var liveSnapshot: SystemMetricsSnapshot?
    private(set) var liveMemoryMetrics: MemoryMetrics?
    /// `true` after the Mac status page was closed for a while, until the next reading arrives.
    private(set) var isLiveSnapshotStale = false
    /// Total CPU load for the menu bar, also read while the panel is closed.
    private(set) var liveCPUPercent: Double?
    var cpuHistory: [Double] = []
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
    /// Sweepit removed files since the map was scanned.
    var isDiskMapOutdated = false
    let diskMapScanner: DiskMapScanner
    var diskMapTask: Task<Void, Never>?
    var diskMapDrillTask: Task<Void, Never>?
    /// Background scans of folders one level below the one being shown, keyed by path.
    @ObservationIgnored var diskMapPrefetchTasks: [String: Task<DiskTreeNode?, Never>] = [:]

    // Apps (Milestone 6). State and actions live in AppModel+Apps.swift.
    let apps: AppsTabState
    // History, trend, growth notes and low-space alert (Milestone 7). See AppModel+History.swift.
    let insights: InsightsState
    // Apps by memory and CPU. See AppModel+AppUsage.swift.
    let appUsage: AppUsageState

    private enum MetricsPollingMode: Equatable {
        case paused
        case backgroundCPU
        case backgroundMemoryCPU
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
    private var volumeTask: Task<Void, Never>?
    private var cleanTask: Task<Void, Never>?
    /// Checks for open apps before the confirmation dialog appears.
    private var cleanPlanTask: Task<Void, Never>?
    /// Reads and clears of the operation log, one after the other, so an older read never wins.
    private(set) var operationHistoryTask: Task<Void, Never>?
    /// Progress reports arrive later than they are sent; those of a finished run are dropped.
    private var progressRunID: UUID?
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
        let fdaStatus = fdaChecker.check()
        self.fdaStatus = fdaStatus
        self.launchAtLoginState = loginController.currentState()
        self.scanSnapshot = ScanSnapshot(items: [], completedProbes: 0, totalProbes: 0, isComplete: false)

        if fdaStatus == .granted { forgetFDABannerDismissal() }

        // Start lightweight background polling immediately for a live CPU or RAM menu-bar metric.
        updateMetricsPolling()
        reloadOperationHistory()
        loadHistory()
        volumeTask = Task { [weak self] in
            // One small reading a minute, so the menu bar and the low-space alert don't wait for a scan.
            while (try? await Task.sleep(for: .seconds(60), tolerance: .seconds(15))) != nil {
                guard let self else { return }
                await self.refreshVolume()
            }
        }
    }

    /// Checks Full Disk Access again. An update of the app or a change in System Settings can take it away.
    func refreshFDAStatus() {
        let status = fdaChecker.check()
        if status != fdaStatus { fdaStatus = status }
        if status == .granted { forgetFDABannerDismissal() }
    }

    /// "Dismiss for now" ends once access is there, so losing it later is not silent.
    private func forgetFDABannerDismissal() {
        if dismissedFDABanner { dismissedFDABanner = false }
    }

    /// Reads free space again and warns when it is low.
    func refreshVolume() async {
        let current = await Task.detached(priority: .utility) { VolumeSummary.current() }.value
        guard let current else { return }
        if current != volume { volume = current }
        checkLowSpaceAlert()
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
        selection.items(in: scanSnapshot)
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

    var offeredPreset: SelectionPreset? {
        selection.offeredPreset(in: scanSnapshot)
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
            return ByteFormatting.compactMenuBar(from: volume.availableBytes)
        case .reclaimable:
            return selectedSizeLabel
        case .cpuLoad:
            if let cpu = liveCPUPercent {
                return "\(Int(cpu.rounded()))%"
            } else {
                return "—%"
            }
        case .memoryUsed:
            return liveMemoryMetrics.map { ByteFormatting.memory(from: $0.usedBytes) } ?? "—"
        case .memoryAndCPU:
            if let memory = liveMemoryMetrics {
                let label = ByteFormatting.memory(from: memory.usedBytes)
                if let cpu = liveCPUPercent {
                    return "\(label) · \(Int(cpu.rounded()))%"
                }
                return "\(label) · —%"
            }
            return "— · —%"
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
        case .memoryUsed, .memoryAndCPU:
            return liveMemoryMetrics?.usedFraction ?? 0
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
        // Otherwise the dialog would still be there next time, asking about an old plan.
        if !visible { discardCleanPlan() }
        if visible {
            refreshFDAStatus()
            Task { await refreshVolume() }
        }
        updateMetricsPolling()
        updateAppUsagePolling()
        updateDiskMapPrefetching()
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

    /// Settings shows all menu-bar choices, so take one full reading even when the selected metric's
    /// lighter background stream is already active.
    func fetchOneShotLivePreviewIfNeeded() {
        previewSampleTask?.cancel()
        let monitor = metricsMonitor
        previewSampleTask = Task { [weak self] in
            let snapshot = await monitor.sampleOnce(warmup: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            if self.liveSnapshot.map({ !$0.isRecent(now: Date()) }) ?? true {
                self.isLiveSnapshotStale = true
            }
            self.ingestLiveSnapshot(snapshot, appendToHistory: false)
        }
    }

    func updateMetricsPolling() {
        let desired: MetricsPollingMode
        if isPanelVisible && page == .macStatus {
            desired = .active
        } else if menuBarMetric == .cpuLoad {
            desired = .backgroundCPU
        } else if menuBarMetric == .memoryUsed || menuBarMetric == .memoryAndCPU {
            desired = .backgroundMemoryCPU
        } else {
            desired = .paused
        }

        guard desired != activePollingMode else { return }

        metricsTask?.cancel()
        metricsTask = nil
        activePollingMode = desired

        guard desired != .paused else { return }
        previewSampleTask?.cancel()

        if desired == .backgroundCPU {
            let percents = metricsMonitor.cpuPercents()
            metricsTask = Task { [weak self] in
                for await percent in percents {
                    guard !Task.isCancelled, let self else { return }
                    self.liveCPUPercent = percent
                }
            }
            return
        }

        if desired == .backgroundMemoryCPU {
            let readings = metricsMonitor.memoryAndCPU(interval: .seconds(3), initialWarmup: .milliseconds(250))
            metricsTask = Task { [weak self] in
                for await reading in readings {
                    guard !Task.isCancelled, let self else { return }
                    self.liveMemoryMetrics = reading.memory
                    if let cpuPercent = reading.cpuPercent {
                        self.liveCPUPercent = cpuPercent
                    }
                }
            }
            return
        }

        let snapshotIsStale = liveSnapshot.map { !$0.isRecent(now: Date()) } ?? true
        isLiveSnapshotStale = isLiveSnapshotStale || snapshotIsStale
        let warmup: Duration = liveSnapshot == nil ? .milliseconds(250) : .milliseconds(150)
        let snapshots = metricsMonitor.snapshots(interval: .milliseconds(1500), initialWarmup: warmup)
        metricsTask = Task { [weak self] in
            for await snapshot in snapshots {
                guard !Task.isCancelled, let self else { return }
                self.ingestLiveSnapshot(snapshot)
            }
        }
    }

    private func ingestLiveSnapshot(_ snapshot: SystemMetricsSnapshot, appendToHistory: Bool = true) {
        liveSnapshot = snapshot
        liveMemoryMetrics = snapshot.memory
        liveCPUPercent = snapshot.cpu.totalPercent
        guard appendToHistory else { return }
        if isLiveSnapshotStale {
            // The chart starts again, so it doesn't join readings from before and after a gap.
            isLiveSnapshotStale = false
            cpuHistory = []
        }
        cpuHistory = MetricsMath.appendRolling(
            snapshot.cpu.totalPercent,
            to: cpuHistory,
            maxCount: Self.maxMetricsHistoryCount
        )
    }

    func startScanIfNeeded() {
        if lastScannedAt == nil && !isScanning {
            refreshStatus()
        }
    }

    /// Updates the disk and permission status and starts a new scan. While a clean runs only the status
    /// is updated: every clean ends with a scan of its own.
    func refreshStatus() {
        // Not part of the scan task: a cancelled scan must not skip the low-space alert.
        Task { await refreshVolume() }
        refreshFDAStatus()
        launchAtLoginState = loginController.currentState()

        guard !isCleaning else { return }
        cancelScan()
        isScanning = true
        completedProbes = 0

        let engine = scanEngine
        scanTask = Task {
            for await snapshot in engine.scanStream() {
                // The history keeps free space as it is now, not as it was before the scan. Read first, so the end
                // of a scan is published and recorded in one step.
                if snapshot.isComplete { await self.refreshVolume() }
                if Task.isCancelled { return }
                self.scanSnapshot = snapshot
                self.completedProbes = snapshot.completedProbes
                self.totalProbes = snapshot.totalProbes
                self.scanDurationSeconds = snapshot.durationSeconds
                self.selection.update(with: snapshot)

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

    /// A cancelled scan publishes and records nothing more.
    private func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    // MARK: - Reclaim Execution & Operation Log

    /// Freezes the current selection and opens the dialog once the apps that own it have been checked.
    func openCleanConfirmation() {
        guard !isCleaning, !isShowingDialog, cleanPlanTask == nil else { return }
        let items = selectedItems
        guard !items.isEmpty else { return }
        let trashReviewItems = trashReviewItems
        let detector = reclaimEngine.runningAppDetector
        let bundleIDs = runningBundleIDsProvider
        let appNames = runningAppNamesProvider

        cleanPlanTask = Task { [weak self] in
            // Reading the command lines starts `ps`.
            let conflicts = await Task.detached(priority: .userInitiated) {
                detector.detectConflicts(
                    for: items,
                    runningBundleIDs: bundleIDs(),
                    runningAppNames: appNames(),
                    commandLines: PathsInUse.liveCommandLines()
                )
            }.value
            guard !Task.isCancelled, let self else { return }
            self.cleanPlanTask = nil
            guard !self.isCleaning, !self.isShowingDialog else { return }
            self.cleanPlan = CleanPlan(items: items, trashReviewItems: trashReviewItems, conflicts: conflicts)
        }
    }

    /// Closes the dialog, or stops it from opening.
    func discardCleanPlan() {
        cleanPlanTask?.cancel()
        cleanPlanTask = nil
        cleanPlan = nil
    }

    /// Cleans exactly what the dialog showed. Does nothing when `plan` is no longer the open one.
    func executeClean(_ plan: CleanPlan) {
        guard !isCleaning, plan == cleanPlan, !plan.items.isEmpty else { return }

        let onProgress = beginCleaning(firstTitle: plan.items.first?.title ?? "", targetCount: plan.targetCount)
        discardCleanPlan()
        selection.didConfirm(plan)
        isStoppingClean = false
        lastCleanSummary = nil
        pageStack = []

        let baseEngine = reclaimEngine
        let projectFolders = insights.projectFolders
        cleanTask = Task { [weak self] in
            let engine = await Task.detached(priority: .userInitiated) {
                baseEngine.allowingTargets(of: plan.items, projectFolders: projectFolders)
            }.value
            let summary = await engine.reclaim(items: plan.items, options: plan.options, onProgress: onProgress)

            guard let self else { return }
            self.lastCleanSummary = summary
            self.cleanTask = nil
            self.isStoppingClean = false
            self.finishCleaning()
        }
    }

    /// Shared start of a clean and an app action. A scan that is still running would report files as they
    /// were before, so it is cancelled. Returns the engine's progress callback.
    func beginCleaning(firstTitle: String, targetCount: Int) -> @Sendable (ReclaimProgress) -> Void {
        cancelScan()
        isCleaning = true
        cleanProgress = ReclaimProgress(
            completedTargets: 0,
            totalTargets: max(1, targetCount),
            currentItemTitle: firstTitle,
            bytesFreedSoFar: 0
        )
        let runID = UUID()
        progressRunID = runID
        return { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, self.progressRunID == runID else { return }
                self.cleanProgress = progress
            }
        }
    }

    /// Shared end of a clean and an app action: reads the log again and rescans.
    func finishCleaning() {
        isCleaning = false
        progressRunID = nil
        cleanProgress = nil
        reloadOperationHistory()
        refreshStatus()
        markDiskMapOutdated()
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
        loadOperationHistory(clearingFirst: false)
    }

    func openOperationLog() {
        open(.activity)
    }

    func clearOperationLog() {
        operationHistory = []
        loadOperationHistory(clearingFirst: true)
    }

    /// The log can hold thousands of paths, so it is read off the main actor.
    private func loadOperationHistory(clearingFirst: Bool) {
        let store = operationLogStore
        let previous = operationHistoryTask
        operationHistoryTask = Task { [weak self] in
            await previous?.value
            let runs = await Task.detached(priority: .userInitiated) {
                if clearingFirst { try? store.clear() }
                return (try? store.loadRecent(limit: 100)) ?? []
            }.value
            self?.operationHistory = runs
        }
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
        selection.state(of: item)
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
        selection.toggle(item)
    }

    func toggleChildSelection(_ child: ScanChildItem) {
        selection.toggle(child)
    }

    func isAllSelected(in risk: RiskTier) -> Bool {
        selection.isAllSelected(in: risk, of: scanSnapshot)
    }

    func canToggleAll(in risk: RiskTier) -> Bool {
        selection.canToggleAll(in: risk, of: scanSnapshot)
    }

    func toggleAll(in risk: RiskTier) {
        selection.toggleAll(in: risk, of: scanSnapshot)
    }

    func applyPreset(_ preset: SelectionPreset) {
        selection.apply(preset, to: scanSnapshot)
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
        refreshFDAStatus()
        if fdaStatus == .granted { refreshStatus() }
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
}
