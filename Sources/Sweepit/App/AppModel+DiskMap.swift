import Foundation
import SweepitCore

// MARK: - Disk Map (Explore)

extension AppModel {
    var isShowingDiskMap: Bool {
        selectedTab == .explore && exploreSubtab == .diskMap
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
            && !isShowingSettings
            && !isShowingOperationLog
            && !isShowingCleanConfirmation
    }

    /// ⌘R: rescans the Disk Map level being shown when on Explore → Disk map, otherwise the Clean scan.
    func refreshVisibleContent() {
        if isShowingDiskMap {
            refreshDiskMap()
            return
        }
        if selectedTab == .live {
            refreshLiveMetricsNow()
        }
        refreshStatus()
    }

    func startDiskMapScanIfNeeded() {
        if isShowingDiskMap && diskMapSnapshot == nil && !isScanningDiskMap {
            scanDiskMapRoot()
        }
    }

    /// Rescans the folder being shown: the whole root at the top level, otherwise just that folder.
    func refreshDiskMap() {
        if diskMapDrillStack.count > 1 {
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
              item.isSelectable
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
        }
    }

    fileprivate func didChangeDiskMapLevel() {
        selectedDiskNode = nil
        hoveredDiskNode = nil
        let path = currentDiskMapPath
        if path == diskMapRootPath {
            cancelDiskMapSubtreeLoad()
        } else if let node = diskMapNode(atPath: path), !node.hasUnloadedChildren {
            cancelDiskMapSubtreeLoad()
        } else if loadingDiskMapPath != path {
            loadDiskMapSubtree(at: path)
        }
    }

    fileprivate func loadDiskMapSubtree(at path: String) {
        cancelDiskMapSubtreeLoad()
        loadingDiskMapPath = path
        let scanner = diskMapScanner
        diskMapDrillTask = Task { [weak self] in
            let scanned = try? await scanner.scan(rootPath: path)
            guard !Task.isCancelled, let self else { return }
            if let scanned {
                self.diskMapLoadedSubtrees[path] = scanned.root
            }
            self.loadingDiskMapPath = nil
        }
    }

    fileprivate func cancelDiskMapSubtreeLoad() {
        diskMapDrillTask?.cancel()
        diskMapDrillTask = nil
        loadingDiskMapPath = nil
    }
}
