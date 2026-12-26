import Foundation
import SweepitCore

// MARK: - Disk Map (Explore)

extension AppModel {
    var isShowingDiskMap: Bool {
        page == .diskMap
    }

    var currentDiskMapPath: String {
        diskMapDrillStack.last ?? diskMapRootPath
    }

    var currentDiskMapNode: DiskTreeNode? {
        diskMapNode(atPath: currentDiskMapPath)
    }

    var isLoadingCurrentDiskMapLevel: Bool {
        loadingDiskMapPath == currentDiskMapPath || (isScanningDiskMap && currentDiskMapNode == nil)
    }

    var canNavigateDiskMapUp: Bool {
        isShowingDiskMap
            && diskMapDrillStack.count > 1
            && !isShowingDialog
    }

    /// ⌘R: rescans the Disk Map level or the apps inventory when one is shown, otherwise the Clean scan.
    func refreshVisibleContent() {
        if isShowingDiskMap {
            refreshDiskMap()
            return
        }
        if isShowingApps {
            scanAppsInventory()
            return
        }
        if page == .macStatus {
            refreshLiveMetricsNow()
        }
        refreshStatus()
    }

    func startDiskMapScanIfNeeded() {
        if isShowingDiskMap && (isDiskMapOutdated || (diskMapSnapshot == nil && !isScanningDiskMap)) {
            scanDiskMapRoot()
        }
    }

    /// Scanning ahead only pays off while the map is on screen. A scan the user asked for goes on, so its
    /// result is there when they come back.
    func updateDiskMapPrefetching() {
        if isPanelVisible && isShowingDiskMap {
            startDiskMapScanIfNeeded()
            prefetchDiskMapChildren()
        } else {
            cancelDiskMapPrefetches(keeping: nil)
        }
    }

    /// Files were removed, so the map scans again the next time it is on screen, or now if it already is.
    func markDiskMapOutdated() {
        guard diskMapSnapshot != nil || isScanningDiskMap else { return }
        isDiskMapOutdated = true
        updateDiskMapPrefetching()
    }

    /// Rescans the folder being shown: the whole root at the top level, otherwise just that folder.
    func refreshDiskMap() {
        if diskMapDrillStack.count > 1 {
            // Scans already running may have read a folder before it changed.
            cancelDiskMapPrefetches(keeping: nil)
            loadDiskMapSubtree(at: currentDiskMapPath)
        } else {
            scanDiskMapRoot()
        }
    }

    func selectDiskMapRoot(_ path: String) {
        let normalized = DiskTreeNode.standardizedPath(path)
        guard !normalized.isEmpty else { return }
        diskMapRootPath = normalized
        diskMapSnapshot = nil
        scanDiskMapRoot()
    }

    func drillIntoDiskNode(_ node: DiskTreeNode) {
        guard node.isDrillable, node.path != currentDiskMapPath else { return }
        diskMapDrillStack.append(node.path)
        didChangeDiskMapLevel()
    }

    func navigateDiskMapUp() {
        guard diskMapDrillStack.count > 1 else { return }
        diskMapDrillStack.removeLast()
        didChangeDiskMapLevel()
    }

    func navigateDiskMap(toBreadcrumbAt index: Int) {
        guard diskMapDrillStack.indices.contains(index), index < diskMapDrillStack.count - 1 else { return }
        diskMapDrillStack.removeSubrange((index + 1)...)
        didChangeDiskMapLevel()
    }

    /// Selects a tile and starts scanning it in the background, so opening it next is instant.
    func selectDiskNode(_ node: DiskTreeNode) {
        selectedDiskNode = node
        if needsDiskMapScan(node) {
            prefetchDiskMapSubtree(at: node.path)
        }
    }

    func setDiskNode(_ node: DiskTreeNode, hovering: Bool) {
        if hovering {
            hoveredDiskNode = node
        } else if hoveredDiskNode?.id == node.id {
            hoveredDiskNode = nil
        }
    }

    func diskReclaimMatch(for node: DiskTreeNode) -> DiskReclaimMatch? {
        diskReclaimIndex.match(for: node)
    }

    func isDiskNodeQueuedForClean(_ node: DiskTreeNode) -> Bool {
        guard let match = diskReclaimMatch(for: node) else { return false }
        if let childID = match.childID {
            return selectedChildIDs.contains(childID)
        }
        return selectedItemIDs.contains(match.scanItemID)
    }

    /// Adds or removes the matching Clean item. Never deletes: cleaning still requires the Clean tab's
    /// confirmation sheet, `PathValidator` and `ReclaimEngine`.
    func toggleDiskNodeInClean(_ node: DiskTreeNode) {
        guard let match = diskReclaimMatch(for: node),
              let item = scanSnapshot.items.first(where: { $0.id == match.scanItemID }),
              item.isSelectable, !item.isSelectedOnlyByHand
        else { return }
        if let childID = match.childID {
            if let child = item.children.first(where: { $0.id == childID }) {
                toggleChildSelection(child)
            }
        } else {
            toggleSelection(for: item)
        }
    }

    fileprivate func diskMapNode(atPath path: String) -> DiskTreeNode? {
        var candidate = path
        while !candidate.isEmpty {
            if let subtree = diskMapLoadedSubtrees[candidate] {
                return subtree.node(atPath: path)
            }
            if candidate == diskMapRootPath || candidate == "/" { break }
            candidate = (candidate as NSString).deletingLastPathComponent
        }
        return diskMapSnapshot?.root.node(atPath: path)
    }

    fileprivate func scanDiskMapRoot() {
        diskMapTask?.cancel()
        cancelDiskMapSubtreeLoad()
        cancelDiskMapPrefetches(keeping: nil)
        isDiskMapOutdated = false
        diskMapLoadedSubtrees = [:]
        diskMapDrillStack = [diskMapRootPath]
        selectedDiskNode = nil
        hoveredDiskNode = nil
        isScanningDiskMap = true

        // On a rescan, keep showing the previous map until the new one is complete.
        let isRescan = diskMapSnapshot != nil
        let stream = diskMapScanner.scanStream(rootPath: diskMapRootPath)
        diskMapTask = Task { [weak self] in
            for await snapshot in stream {
                guard !Task.isCancelled, let self else { return }
                if snapshot.isComplete || !isRescan {
                    self.diskMapSnapshot = snapshot
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.isScanningDiskMap = false
            self.prefetchDiskMapChildren()
        }
    }

    fileprivate func didChangeDiskMapLevel() {
        selectedDiskNode = nil
        hoveredDiskNode = nil
        let path = currentDiskMapPath
        cancelDiskMapPrefetches(keeping: path)
        if path == diskMapRootPath {
            cancelDiskMapSubtreeLoad()
            prefetchDiskMapChildren()
        } else if let node = diskMapNode(atPath: path), !node.hasUnloadedChildren {
            cancelDiskMapSubtreeLoad()
            prefetchDiskMapChildren()
        } else if loadingDiskMapPath != path {
            loadDiskMapSubtree(at: path)
        }
    }

    fileprivate func loadDiskMapSubtree(at path: String) {
        cancelDiskMapSubtreeLoad()
        loadingDiskMapPath = path
        // Reuse a background scan of this folder if one is already running.
        let pending = diskMapPrefetchTasks.removeValue(forKey: path)
        let scanner = diskMapScanner
        diskMapDrillTask = Task { [weak self] in
            let root: DiskTreeNode?
            if let pending {
                // Otherwise it goes on after a cancel and can overwrite a newer result.
                root = await withTaskCancellationHandler { await pending.value } onCancel: { pending.cancel() }
            } else {
                root = try? await scanner.scan(rootPath: path).root
            }
            guard !Task.isCancelled, let self else { return }
            if let root {
                self.diskMapLoadedSubtrees.replaceFolder(at: path, with: root)
            }
            self.loadingDiskMapPath = nil
            if path == self.currentDiskMapPath {
                self.prefetchDiskMapChildren()
            }
        }
    }

    /// How many of the current folder's largest subfolders to scan ahead of a drill-down.
    private static let prefetchLimit = 3

    /// Scans the largest not-yet-scanned subfolders of the folder being shown, one level ahead.
    fileprivate func prefetchDiskMapChildren() {
        guard isPanelVisible, isShowingDiskMap, !isScanningDiskMap, let node = currentDiskMapNode else { return }
        let candidates = node.children
            .filter(needsDiskMapScan)
            .prefix(Self.prefetchLimit)
        for child in candidates {
            prefetchDiskMapSubtree(at: child.path)
        }
    }

    /// True when drilling into `node` would have to wait for a scan.
    fileprivate func needsDiskMapScan(_ node: DiskTreeNode) -> Bool {
        node.isDrillable && node.hasUnloadedChildren && diskMapLoadedSubtrees[node.path] == nil
    }

    fileprivate func prefetchDiskMapSubtree(at path: String) {
        guard diskMapPrefetchTasks[path] == nil, loadingDiskMapPath != path else { return }
        let scanner = diskMapScanner
        diskMapPrefetchTasks[path] = Task(priority: .utility) { [weak self] in
            let root = try? await scanner.scan(rootPath: path).root
            guard !Task.isCancelled, let self else { return root }
            self.diskMapPrefetchTasks[path] = nil
            if let root {
                self.diskMapLoadedSubtrees[path] = root
            }
            return root
        }
    }

    /// Cancels background scans that are not direct subfolders of `path` (all of them when nil).
    fileprivate func cancelDiskMapPrefetches(keeping path: String?) {
        for (prefetchPath, task) in diskMapPrefetchTasks {
            let parent = (prefetchPath as NSString).deletingLastPathComponent
            if let path, parent == path || prefetchPath == path { continue }
            task.cancel()
            diskMapPrefetchTasks[prefetchPath] = nil
        }
    }

    fileprivate func cancelDiskMapSubtreeLoad() {
        diskMapDrillTask?.cancel()
        diskMapDrillTask = nil
        loadingDiskMapPath = nil
    }
}
