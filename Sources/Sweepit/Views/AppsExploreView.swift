import SweepitCore
import SwiftUI

/// Explore → Apps: installed apps grouped into Unused and In use, sorted by size.
struct AppsExploreView: View {
    @Bindable var model: AppModel

    private var state: AppsTabState { model.apps }

    var body: some View {
        VStack(alignment: .leading, spacing: SweepitTokens.stackGap) {
            if let result = state.lastResult {
                resultBanner(result)
            }

            if let snapshot = state.snapshot, !snapshot.apps.isEmpty {
                headline(snapshot)
                appList(snapshot)
            } else {
                emptyOrScanningCard
            }
        }
        .sheet(item: Bindable(state).pendingAction) { pending in
            confirmationSheet(for: pending)
                .interactiveDismissDisabled(model.isCleaning)
        }
    }

    // MARK: - Headline

    private func headline(_ snapshot: AppInventorySnapshot) -> some View {
        let unused = snapshot.unusedApps(now: Date())
        let unusedBytes = unused.reduce(0) { $0 + $1.totalBytes }

        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Not opened in over \(AppUsage.unusedMonths) months")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(ByteFormatting.string(from: unusedBytes))
                        .font(.system(size: 27, weight: .semibold))
                        .monospacedDigit()
                    Text("in \(unused.count) \(unused.count == 1 ? "app" : "apps")")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Text(headlineDetail(snapshot))
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if state.isScanning {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 2)
    }

    private func headlineDetail(_ snapshot: AppInventorySnapshot) -> String {
        if state.isScanning && state.totalCount > 0 && state.sizedCount < state.totalCount {
            return "Sizing \(state.sizedCount)/\(state.totalCount) apps…"
        }
        let total = snapshot.apps.reduce(0) { $0 + $1.totalBytes }
        let unknown = snapshot.apps.count { $0.lastUsed == nil }
        var parts = ["\(snapshot.totalCount) apps", "\(ByteFormatting.string(from: total)) total"]
        if unknown > 0 {
            parts.append("\(unknown) never seen by Spotlight")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - List

    private func appList(_ snapshot: AppInventorySnapshot) -> some View {
        let now = Date()
        let unused = snapshot.unusedApps(now: now)
        let inUse = snapshot.inUseApps(now: now)
        let largest = max(1, snapshot.apps.map(\.totalBytes).max() ?? 1)

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if !unused.isEmpty {
                    section(title: "Unused", hint: "Over \(AppUsage.unusedMonths) months", apps: unused, largest: largest, color: SweepitColor.review)
                }
                if !inUse.isEmpty {
                    section(title: "In use", hint: "Or last use unknown", apps: inUse, largest: largest, color: SweepitColor.kept)
                }
            }
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func section(title: String, hint: String, apps: [InstalledApp], largest: Int64, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(color)
                    .frame(width: 7.5, height: 7.5)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text(ByteFormatting.string(from: apps.reduce(0) { $0 + $1.totalBytes }))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text("· \(apps.count) \(apps.count == 1 ? "app" : "apps") · \(hint)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 2)
            .padding(.top, 2)

            VStack(spacing: 0) {
                ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                    if index > 0 {
                        Divider()
                            .padding(.leading, 42)
                    }
                    AppInventoryRowView(
                        app: app,
                        largestBytes: largest,
                        isExpanded: model.isAppExpanded(app),
                        isRunning: model.isAppRunning(app),
                        cacheBlock: model.appActionBlock(.clearCache, for: app),
                        uninstallBlock: model.appActionBlock(.uninstall, for: app),
                        isBusy: model.isCleaning,
                        onToggleExpand: {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                model.toggleAppExpanded(app)
                            }
                        },
                        onClearCache: { model.requestAppAction(.clearCache, for: app) },
                        onUninstall: { model.requestAppAction(.uninstall, for: app) },
                        onReveal: { path in model.revealPathInFinder(path) }
                    )
                }
            }
            .background(
                RoundedRectangle(cornerRadius: SweepitTokens.cardRadius, style: .continuous)
                    .fill(SweepitColor.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SweepitTokens.cardRadius, style: .continuous)
                    .strokeBorder(SweepitColor.hairline, lineWidth: 0.5)
            )
        }
    }

    private var emptyOrScanningCard: some View {
        VStack(spacing: 8) {
            if state.isScanning || state.snapshot == nil {
                ProgressView()
                    .controlSize(.small)
                Text("Finding installed apps…")
                    .font(.system(size: 13, weight: .semibold))
                Text("Checking /Applications, ~/Applications and each app's Library folders.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.secondary)
                Text("No removable apps found")
                    .font(.system(size: 13.5, weight: .semibold))
                Text("Apple's built-in apps live on the read-only system volume and aren't listed.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sweepitCard(padding: 16)
    }

    // MARK: - Result banner

    private func resultBanner(_ result: AppActionResult) -> some View {
        let summary = result.summary
        let failed = summary.failedCount > 0
        let accent = failed ? SweepitColor.review : SweepitColor.safe
        let verb = result.action == .uninstall ? "Moved \(result.appName) to Trash" : "Cleared \(result.appName) cache"
        let headline = summary.cleanedCount > 0
            ? "\(verb) · \(ByteFormatting.string(from: summary.totalBytesFreed))"
            : "Nothing was removed"

        var parts: [String] = []
        if summary.trashedCount > 0 { parts.append("\(summary.trashedCount) moved to Trash") }
        if summary.deletedCount > 0 { parts.append("\(summary.deletedCount) cleared") }
        if summary.skippedCount > 0 { parts.append("\(summary.skippedCount) skipped") }
        if summary.failedCount > 0 { parts.append("\(summary.failedCount) failed") }
        let detail = summary.outcomes.first { $0.disposition == .failed }?.reason
            ?? (parts.isEmpty ? "No changes made" : parts.joined(separator: " · "))

        return HStack(spacing: 8) {
            Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 13.5))
                .foregroundStyle(accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(headline)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Button("View log") { model.openOperationLog() }
                .buttonStyle(.link)
                .font(.system(size: 11.5, weight: .medium))
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { model.dismissAppActionResult() }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(accent.opacity(0.11)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(accent.opacity(0.28), lineWidth: 0.5))
    }

    // MARK: - Confirmation

    private func confirmationSheet(for pending: PendingAppAction) -> some View {
        let items = model.pendingAppActionItem.map { [$0] } ?? []
        let context: ConfirmationContext = switch pending.action {
        case .clearCache:
            ConfirmationContext(
                title: "Clear \(pending.app.displayName) cache",
                subtitle: "Removes the app's cache folders. They rebuild automatically the next time it runs. Its data and settings are kept.",
                confirmVerb: "Clear",
                progressVerb: "Clearing…",
                footnote: "Only these paths are allowed. Each is verified before removal, symlinks are refused, and the run is logged."
            )
        case .uninstall:
            ConfirmationContext(
                title: "Uninstall \(pending.app.displayName)",
                subtitle: "Moves the app and the leftovers you keep ticked to the Trash, so you can put them back. Matched by bundle ID \(pending.app.bundleID) only.",
                confirmVerb: "Move to Trash",
                progressVerb: "Moving to Trash…",
                footnote: "Everything goes to the Trash, never deleted. Each path is verified before it moves, symlinks are refused, and the run is logged.",
                pathPicker: ConfirmationContext.PathPicker(
                    candidates: model.pendingUninstallCandidates,
                    lockedPaths: [pending.app.bundlePath],
                    onToggle: { child in model.toggleUninstallPath(child) }
                )
            )
        }

        return CleanConfirmationSheet(
            items: items,
            trashReviewItems: true,
            runningAppConflicts: [],
            isCleaning: model.isCleaning,
            progress: model.cleanProgress,
            context: context,
            onCancel: { model.cancelPendingAppAction() },
            onConfirm: { model.confirmPendingAppAction() }
        )
    }
}
