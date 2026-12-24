import SweepitCore
import SwiftUI

/// The menu bar panel: the system's glass window holding a toolbar, the current page and the floating
/// Clean bar. Confirmations open as sheets.
struct PanelRootView: View {
    @Bindable var model: AppModel

    @State private var scrolledTitle = ""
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
        .overlay(alignment: .top) { if hasFixedTitle { toolbarTitle } }
        .panelBar(edge: .bottom) {
            if model.showsActionBar {
                ActionBarView(model: model)
                    .padding(SweepitTokens.outerPadding)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .smoothly(model.page)
        .smoothly(model.showsActionBar)
        .onPreferenceChange(ToolbarTitleKey.self) { title in
            Task { @MainActor in scrolledTitle = title }
        }
        .sheet(isPresented: $model.isShowingCleanConfirmation) { cleanConfirmation }
        .sheet(item: pendingAppAction) { pending in
            AppActionConfirmation(model: model, pending: pending)
                .interactiveDismissDisabled(model.isCleaning)
        }
        .frame(width: SweepitTokens.panelWidth, height: SweepitTokens.panelHeight)
        .background(keyboardShortcuts)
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
        .overlay { if !hasFixedTitle { toolbarTitle } }
    }

    /// Pages whose title is always in the toolbar. It is drawn over the bar, not in it: with text
    /// inside, macOS rules a line under the bar, which should only appear once a page has scrolled.
    private var hasFixedTitle: Bool { model.page == .home || model.page == .settings }

    private var toolbarTitle: some View {
        Text(model.page == .home ? "Sweepit" : scrolledTitle)
            .font(.headline)
            .lineLimit(1)
            .contentTransition(.opacity)
            .smoothly(scrolledTitle)
            .padding(.horizontal, 100)
            .frame(height: SweepitTokens.toolbarHeight)
            .allowsHitTesting(false)
            .accessibilityHidden(model.page != .home)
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

    private var cleanConfirmation: some View {
        CleanConfirmationSheet(
            items: model.selectedItems,
            trashReviewItems: model.trashReviewItems,
            runningAppConflicts: model.runningAppConflicts,
            isCleaning: model.isCleaning,
            progress: model.cleanProgress,
            onCancel: { model.isShowingCleanConfirmation = false },
            onConfirm: { model.executeClean() }
        )
    }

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
