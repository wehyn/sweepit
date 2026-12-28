import SweepitCore
import SwiftUI

/// The menu bar panel: the system's glass window holding a toolbar, the current page and the floating
/// Clean bar. Confirmations open as sheets.
struct PanelRootView: View {
    @Bindable var model: AppModel
    @ObservedObject private var updates = UpdateManager.shared

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The leaving and the arriving page overlap while they slide.
        ZStack {
            page
                .id(model.page)
                .transition(reduceMotion ? AnyTransition.identity : AnyTransition(PageSlide(model: model)))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelBar(edge: .top) { toolbar }
        .panelBar(edge: .bottom) {
            if model.showsActionBar {
                ActionBarView(model: model)
                    .padding(SweepitTokens.outerPadding)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .smoothly(model.page)
        .smoothly(model.showsActionBar)
        .sheet(item: $model.cleanPlan) { plan in
            CleanConfirmationSheet(
                plan: plan,
                isCleaning: model.isCleaning,
                progress: model.cleanProgress,
                onCancel: { model.discardCleanPlan() },
                onConfirm: { model.executeClean(plan) }
            )
            .environment(\.isOnSheet, true)
        }
        .sheet(item: pendingAppAction) { pending in
            AppActionConfirmation(model: model, pending: pending)
                .interactiveDismissDisabled(model.isCleaning)
                .environment(\.isOnSheet, true)
        }
        .frame(width: SweepitTokens.panelWidth, height: SweepitTokens.panelHeight)
        .background(keyboardShortcuts)
        .background(SweepitColor.panelSurface, ignoresSafeAreaEdges: .all)
        .followsSystemAppearance()
        .onAppear {
            model.setPanelVisible(true)
            model.startScanIfNeeded()
        }
        .onDisappear {
            model.setPanelVisible(false)
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            if model.page != .home {
                ToolbarGlassButton(title: "Back", systemImage: "chevron.left") { model.goBack() }
            }
            Spacer()
            if updates.showReminder {
                Button("Update Available…") { updates.checkForUpdates() }
                    .disabled(model.isCleaning || !updates.canCheck)
            }
            if canRefresh {
                ToolbarGlassButton(title: refreshTitle, systemImage: "arrow.clockwise", isBusy: isRefreshing) {
                    model.refreshVisibleContent()
                }
                .disabled(model.isCleaning)
            }
            if model.page == .home {
                ToolbarGlassButton(title: "Settings", systemImage: "slider.horizontal.3") { model.open(.settings) }
            }
        }
        .padding(.horizontal, SweepitTokens.outerPadding)
        .frame(height: SweepitTokens.toolbarHeight)
    }

    private var canRefresh: Bool {
        switch model.page {
        case .home, .tier, .applications, .diskMap: true
        case .item, .activity, .macStatus, .settings: false
        }
    }

    private var refreshTitle: String {
        switch model.page {
        case .diskMap: "Scan this folder again (⌘R)"
        case .applications: "Scan apps again (⌘R)"
        default: "Scan again (⌘R)"
        }
    }

    private var isRefreshing: Bool {
        switch model.page {
        case .diskMap: model.isScanningDiskMap
        case .applications: model.apps.isScanning
        default: model.isScanning
        }
    }

    // MARK: - Page

    @ViewBuilder
    private var page: some View {
        switch model.page {
        case .home: HomePageView(model: model)
        case .tier(let tier): TierPageView(model: model, tier: tier)
        case .item(let id): ItemPageView(model: model, itemID: id)
        case .applications: AppsExploreView(model: model)
        case .diskMap: DiskMapView(model: model)
        case .activity: ActivityPageView(model: model)
        case .macStatus: MacStatusPageView(model: model)
        case .settings: SettingsPageView(model: model)
        }
    }

    // MARK: - Dialogs

    private var pendingAppAction: Binding<PendingAppAction?> {
        Binding(get: { model.apps.pendingAction }, set: { if $0 == nil { model.cancelPendingAppAction() } })
    }

    // MARK: - Keyboard

    private var keyboardShortcuts: some View {
        Group {
            Button("") { model.open(.home) }
                .keyboardShortcut("1", modifiers: .command)
            Button("") { model.open(.applications) }
                .keyboardShortcut("2", modifiers: .command)
            Button("") { model.open(.diskMap) }
                .keyboardShortcut("3", modifiers: .command)
            Button("") { model.open(.macStatus) }
                .keyboardShortcut("4", modifiers: .command)
            Button("") { model.open(.settings) }
                .keyboardShortcut(",", modifiers: .command)
            Button("") { model.refreshVisibleContent() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.isCleaning || !canRefresh)
            Button("") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
                .disabled(model.isCleaning)
            // Disabled at home so Esc keeps its default behaviour there and closes the panel.
            Button("") { model.goBack() }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(model.pageStack.isEmpty)
            Button("") { model.navigateDiskMapUp() }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(!model.canNavigateDiskMapUp)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .disabled(model.isShowingDialog)
    }
}
