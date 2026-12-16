import SwiftUI

struct PanelRootView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            tabBar
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

            VStack(spacing: SweepitTokens.stackGap) {
                if model.shouldShowFDABanner {
                    FDAOnboardingBanner(
                        isBundledApp: model.isBundledApp,
                        onOpenSettings: { model.openFullDiskAccessSettings() },
                        onRevealApp: { model.revealAppBundleInFinder() },
                        onRecheck: { model.recheckFullDiskAccess() },
                        onDismiss: { model.dismissedFDABanner = true }
                    )
                }

                Group {
                    switch model.selectedTab {
                    case .clean:
                        CleanTabView(model: model)
                    case .explore:
                        ExploreTabView(model: model)
                    case .live:
                        LiveTabView(model: model)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, SweepitTokens.outerPadding)
            .padding(.bottom, SweepitTokens.outerPadding)
        }
        .frame(width: SweepitTokens.panelWidth, height: SweepitTokens.panelHeight)
        .background(.ultraThinMaterial)
        .background(keyboardShortcuts)
        .onAppear {
            model.setPanelVisible(true)
            model.startScanIfNeeded()
        }
        .onDisappear {
            model.setPanelVisible(false)
        }
        .sheet(isPresented: $model.isShowingOperationLog) {
            OperationLogSheet(model: model) {
                model.isShowingOperationLog = false
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [SweepitColor.safe, SweepitColor.safeButton],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "sparkles")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 20, height: 20)

            Text("Sweepit")
                .font(.system(size: 14, weight: .semibold))

            Text(model.scanStatusText)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            Button {
                model.refreshVisibleContent()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12.5, weight: .medium))
                    .rotationEffect(.degrees(model.isScanning ? 360 : 0))
                    .animation(
                        model.isScanning
                            ? .linear(duration: 0.7).repeatForever(autoreverses: false)
                            : .default,
                        value: model.isScanning
                    )
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(model.isShowingDiskMap ? "Rescan disk map (⌘R)" : model.isShowingApps ? "Rescan apps (⌘R)" : "Refresh disk status (⌘R)")

            Button {
                model.isShowingSettings.toggle()
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Settings")
            .popover(isPresented: $model.isShowingSettings, arrowEdge: .bottom) {
                SettingsPopoverView(model: model)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.top, 11)
        .padding(.bottom, 9)
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(SweepitTab.allCases) { tab in
                let isSelected = model.selectedTab == tab
                Button {
                    model.selectedTab = tab
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: 11.5, weight: .medium))
                        Text(tab.title)
                            .font(.system(size: 12, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .background(
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .fill(isSelected ? SweepitColor.activeTab : .clear)
                            .shadow(color: isSelected ? .black.opacity(0.14) : .clear, radius: 1.5, y: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(SweepitColor.controlFill)
        )
    }

    private var keyboardShortcuts: some View {
        Group {
            Button("") { model.selectedTab = .clean }
                .keyboardShortcut("1", modifiers: .command)
            Button("") { model.selectedTab = .explore }
                .keyboardShortcut("2", modifiers: .command)
            Button("") { model.selectedTab = .live }
                .keyboardShortcut("3", modifiers: .command)
            Button("") { model.refreshVisibleContent() }
                .keyboardShortcut("r", modifiers: .command)
            // Up one Disk Map folder; disabled at the root so Esc keeps its default behaviour there.
            Button("") { model.navigateDiskMapUp() }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(!model.canNavigateDiskMapUp)
            Button("") { model.navigateDiskMapUp() }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(!model.canNavigateDiskMapUp)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
    }
}
