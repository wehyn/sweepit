import SweepitCore

/// Pages of the menu bar panel. `home` is the root; the others open on top of it.
enum PanelPage: Hashable {
    case home
    case tier(RiskTier)
    case item(ScanItem.ID)
    case applications
    case diskMap
    case activity
    case macStatus
    case settings
}

// MARK: - Navigation

extension AppModel {
    var page: PanelPage { pageStack.last ?? .home }

    /// A dialog covers the page, so page shortcuts must not act underneath it.
    var isShowingDialog: Bool {
        cleanPlan != nil || apps.pendingAction != nil || appUsage.quitter.pendingForceQuit != nil
    }

    /// Pages where the floating Clean bar is shown.
    var showsActionBar: Bool {
        if isCleaning && apps.pendingAction == nil { return true }
        switch page {
        case .home, .tier(.safe), .tier(.review): return !scanSnapshot.items.isEmpty
        case .item(let id):
            // Sweepit never removes Manual items, so a Clean button there would suggest it does.
            return !scanSnapshot.items.isEmpty && scanSnapshot.items.first { $0.id == id }?.risk != .manual
        default: return false
        }
    }

    func open(_ page: PanelPage) {
        guard page != .home else {
            pageStack = []
            return
        }
        if self.page != page { pageStack.append(page) }
    }

    /// Esc and the Back button: up one Disk Map folder first, then back one page.
    func goBack() {
        guard !isShowingDialog else { return }
        if canNavigateDiskMapUp {
            navigateDiskMapUp()
        } else if !pageStack.isEmpty {
            pageStack.removeLast()
        }
    }

    func pageDidChange() {
        updateMetricsPolling()
        updateAppUsagePolling()
        startDiskMapScanIfNeeded()
        updateDiskMapPrefetching()
        startAppsInventoryIfNeeded()
        if page == .settings {
            fetchOneShotLivePreviewIfNeeded()
            loadDefaultProjectRoots()
        }
        if page == .activity { reloadOperationHistory() }
    }
}
