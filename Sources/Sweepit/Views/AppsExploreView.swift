import SweepitCore
import SwiftUI

/// Applications page: installed apps grouped into Unused and In use, sorted by size.
struct AppsExploreView: View {
    @Bindable var model: AppModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var state: AppsTabState { model.apps }
    private var animation: Animation? { reduceMotion ? nil : PanelMotion.smooth }

    var body: some View {
        PanelPageScaffold(title: "Applications", subtitle: subtitle) {
            if let result = state.lastResult {
                resultBanner(result)
            }
            if let snapshot = state.snapshot, !snapshot.apps.isEmpty {
                appList(snapshot)
            } else {
                emptyOrScanningCard
            }
        }
    }

    private var subtitle: String? {
        guard let snapshot = state.snapshot, !snapshot.apps.isEmpty else { return nil }
        if state.isScanning && state.totalCount > 0 && state.sizedCount < state.totalCount {
            return "Sizing \(state.sizedCount) of \(Self.appCount(state.totalCount))…"
        }
        let unknown = snapshot.apps.count { $0.lastUsed == nil }
        let total = "\(Self.appCount(snapshot.totalCount)), \(Self.totalSize(snapshot.apps))"
        return unknown > 0 ? "\(total) · \(unknown) never seen by Spotlight" : total
    }

    // MARK: - List

    @ViewBuilder
    private func appList(_ snapshot: AppInventorySnapshot) -> some View {
        let now = Date()
        let unused = snapshot.unusedApps(now: now)
        let inUse = snapshot.inUseApps(now: now)

        unusedSummary(unused)
        if !unused.isEmpty {
            section("Unused · \(Self.appCount(unused.count)), \(Self.totalSize(unused))", apps: unused)
        }
        if !inUse.isEmpty {
            section(
                "In use · \(Self.appCount(inUse.count)), \(Self.totalSize(inUse))",
                help: "Includes apps whose last use is unknown",
                apps: inUse
            )
        }
        Text("Uninstalled apps go to the Trash.")
            .font(.callout)
            .foregroundStyle(SweepitColor.muted)
            .padding(.horizontal, SweepitTokens.headingInset)
            .padding(.top, -6)
    }

    private func unusedSummary(_ unused: [InstalledApp]) -> some View {
        RowGroup {
            PanelRow(title: "Not opened in over \(AppUsage.unusedMonths) months", subtitle: Self.appCount(unused.count)) {
                TileIcon(systemImage: "clock", color: SweepitColor.review)
            } trailing: {
                RowValue(text: Self.totalSize(unused))
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func section(_ caption: String, help: String = "", apps: [InstalledApp]) -> some View {
        SectionCaption(text: caption)
            .help(help)
        // Not a RowGroup: that builds every row at once, and a Mac can have hundreds of apps.
        LazyVStack(spacing: 0) {
            ForEach(apps) { app in
                VStack(spacing: 0) {
                    if app.id != apps.first?.id {
                        RowDivider()
                    }
                    row(app)
                }
            }
        }
        .sweepitCard(padding: 0)
    }

    private func row(_ app: InstalledApp) -> some View {
        AppInventoryRowView(
            app: app,
            isExpanded: model.isAppExpanded(app),
            isRunning: model.isAppRunning(app),
            cacheBlock: model.appActionBlock(.clearCache, for: app),
            uninstallBlock: model.appActionBlock(.uninstall, for: app),
            isBusy: model.isCleaning,
            onToggleExpand: { withAnimation(animation) { model.toggleAppExpanded(app) } },
            onClearCache: { model.requestAppAction(.clearCache, for: app) },
            onUninstall: { model.requestAppAction(.uninstall, for: app) },
            onReveal: { path in model.revealPathInFinder(path) }
        )
    }

    private static func appCount(_ count: Int) -> String {
        "\(count) \(count == 1 ? "app" : "apps")"
    }

    private static func totalSize(_ apps: [InstalledApp]) -> String {
        ByteFormatting.string(from: apps.reduce(0) { $0 + $1.totalBytes })
    }

    // MARK: - Empty and scanning

    private var emptyOrScanningCard: some View {
        Group {
            if state.isScanning || state.snapshot == nil {
                PanelMessage(
                    title: "Finding installed apps…",
                    message: "Checking /Applications, ~/Applications and each app's Library folders."
                )
            } else {
                PanelMessage(
                    systemImage: "square.grid.2x2.fill",
                    color: SweepitColor.applications,
                    title: "No removable apps found",
                    message: "Apple's built-in apps are part of macOS, so they aren't listed."
                )
            }
        }
        .sweepitCard(padding: 0)
    }

    // MARK: - Result banner

    private func resultBanner(_ result: AppActionResult) -> some View {
        let failed = result.summary.failedCount > 0
        return NoticeCard(
            systemImage: failed ? "exclamationmark.triangle.fill" : "checkmark",
            color: failed ? SweepitColor.review : SweepitColor.safe,
            title: resultTitle(result),
            message: resultMessage(result.summary)
        ) {
            HStack(spacing: 8) {
                Button("View log") { model.openOperationLog() }
                    .buttonStyle(.link)
                    .fixedSize()
                Button {
                    withAnimation(animation) { model.dismissAppActionResult() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SweepitColor.muted)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
        }
    }

    private func resultTitle(_ result: AppActionResult) -> String {
        guard result.summary.cleanedCount > 0 else { return "Nothing was removed" }
        let size = ByteFormatting.string(from: result.summary.totalBytesFreed)
        return result.action == .uninstall
            ? "Moved \(result.appName) to the Trash, \(size)"
            : "Cleared \(result.appName) cache, \(size)"
    }

    private func resultMessage(_ summary: ReclaimRunSummary) -> String {
        if let reason = summary.outcomes.first(where: { $0.disposition == .failed })?.reason { return reason }
        var parts: [String] = []
        if summary.trashedCount > 0 { parts.append("\(summary.trashedCount) moved to the Trash") }
        if summary.deletedCount > 0 { parts.append("\(summary.deletedCount) cleared") }
        if summary.skippedCount > 0 { parts.append("\(summary.skippedCount) skipped") }
        if summary.failedCount > 0 { parts.append("\(summary.failedCount) failed") }
        return parts.isEmpty ? "No changes made" : parts.joined(separator: " · ")
    }
}
