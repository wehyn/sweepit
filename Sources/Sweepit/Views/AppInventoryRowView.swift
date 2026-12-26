import AppKit
import SweepitCore
import SwiftUI

/// One installed app: icon, name, last opened, total size and Uninstall. Expands to show every
/// folder with its path, why an action is blocked, and the cache-clear action.
struct AppInventoryRowView: View {
    let app: InstalledApp
    let isExpanded: Bool
    let isRunning: Bool
    let cacheBlock: AppActionBlock?
    let uninstallBlock: AppActionBlock?
    let isBusy: Bool
    let onToggleExpand: () -> Void
    let onClearCache: () -> Void
    let onUninstall: () -> Void
    let onReveal: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            summaryRow
            if isExpanded {
                detail
            }
        }
    }

    // MARK: - Summary row

    private var summaryRow: some View {
        HStack(spacing: 0) {
            Button(action: onToggleExpand) { summaryLabel }
                .buttonStyle(.plain)
                .help(uninstallBlock?.message ?? (isExpanded ? "Hide details" : "Show details"))
                .accessibilityElement(children: .combine)
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if uninstallBlock == nil {
                Button("Uninstall…", action: onUninstall)
                    .panelButton(.row)
                    .fixedSize()
                    .disabled(isBusy || !app.isSized)
                    .help("Uninstall \(app.displayName)…")
                    .accessibilityLabel("Uninstall \(app.displayName)…")
                    .padding(.trailing, SweepitTokens.cardPadding)
            }
        }
        .rowHover()
    }

    private var summaryLabel: some View {
        HStack(spacing: 12) {
            Image(nsImage: ScanIconProvider.fileIcon(forPath: app.bundlePath))
                .resizable()
                .interpolation(.high)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(app.displayName)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    RowChevron()
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                subtitle
                    .font(.subheadline)
                    .foregroundStyle(SweepitColor.muted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            RowValue(
                text: app.isSized ? ByteFormatting.string(from: app.totalBytes) : "Sizing…",
                color: app.isSized ? .primary : SweepitColor.muted
            )
        }
        .padding(.leading, SweepitTokens.cardPadding)
        .padding(.trailing, uninstallBlock == nil ? 10 : SweepitTokens.cardPadding)
        .padding(.vertical, 10)
        .frame(minHeight: SweepitTokens.rowMinHeight)
        .contentShape(Rectangle())
    }

    /// Says up front why a row has no Uninstall button; the expanded row has the full reason.
    private var subtitle: Text {
        if isRunning {
            return Text("Open now").foregroundStyle(SweepitColor.warningText) + Text(", quit it to uninstall")
        }
        if case .helperRunning = uninstallBlock {
            return Text("Running in background").foregroundStyle(SweepitColor.warningText) + Text(", quit it to uninstall")
        }
        let lastOpened = Self.lastOpenedText(app.lastUsed)
        return Text(app.removability.isRemovable ? lastOpened : "\(lastOpened) · Can't be uninstalled")
    }

    // MARK: - Expanded detail

    private var detail: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isRunning {
                notice(
                    icon: "exclamationmark.triangle.fill",
                    color: SweepitColor.warningText,
                    text: "\(app.displayName) is running. Quit it to clear its cache or uninstall it."
                )
            }
            if let uninstallBlock, case .helperRunning = uninstallBlock {
                notice(
                    icon: "exclamationmark.triangle.fill",
                    color: SweepitColor.warningText,
                    text: uninstallBlock.message
                )
            }
            if let reason = app.removability.reason {
                notice(icon: "lock.fill", color: SweepitColor.muted, text: "Sweepit can't uninstall this app. \(reason)")
            }

            if app.isSized {
                AppSizeBar(app: app)
            }

            ForEach(AppStorageKind.allCases, id: \.self) { kind in
                kindGroup(kind)
            }

            Text(details)
                .font(.subheadline)
                .foregroundStyle(SweepitColor.muted)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(details)

            if app.cacheBytes > 0 {
                Button("Clear \(ByteFormatting.string(from: app.cacheBytes)) cache…", action: onClearCache)
                    .panelButton(.row)
                    .disabled(cacheBlock != nil || isBusy || !app.isSized)
                    .help(cacheBlock?.message ?? "Caches rebuild automatically")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Lines up with the app name above.
        .padding(.leading, SweepitTokens.rowTextInset)
        .padding(.trailing, SweepitTokens.cardPadding)
        .padding(.top, 4)
        .padding(.bottom, 14)
    }

    private var details: String {
        [app.bundleID, app.version.map { "Version \($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private func kindGroup(_ kind: AppStorageKind) -> some View {
        let folders: [AppFolder] = switch kind {
        case .app: [app.bundleFolder]
        case .data: app.dataFolders.sorted { $0.bytes > $1.bytes }
        case .caches: app.cacheFolders.sorted { $0.bytes > $1.bytes }
        }
        if !folders.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(AppSizeBar.color(for: kind))
                        .frame(width: 7, height: 7)
                    Text(kind.title)
                    Spacer()
                    Text(ByteFormatting.adaptive(from: app.bytes(for: kind)))
                        .monospacedDigit()
                }
                .font(.callout.weight(.semibold))
                ForEach(folders) { folder in
                    AppFolderLine(folder: folder, onReveal: { onReveal(folder.path) })
                }
            }
        }
    }

    private func notice(icon: String, color: Color, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon)
                .font(.subheadline)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(color)
    }

    static func lastOpenedText(_ date: Date?) -> String {
        guard let date else { return "Last opened: unknown" }
        let days = Int(Date().timeIntervalSince(date) / 86_400)
        if days < 1 { return "Last opened today" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return "Last opened \(formatter.localizedString(for: date, relativeTo: Date()))"
    }
}

/// Flat App / Data / Caches bar showing how one app's total splits up.
struct AppSizeBar: View {
    let app: InstalledApp

    static func color(for kind: AppStorageKind) -> Color {
        switch kind {
        case .app: SweepitColor.applications
        case .data: SweepitColor.activity
        case .caches: SweepitColor.safe
        }
    }

    private var kinds: [AppStorageKind] {
        AppStorageKind.allCases.filter { app.bytes(for: $0) > 0 }
    }

    var body: some View {
        GeometryReader { geo in
            let gaps = CGFloat(max(0, kinds.count - 1))
            let total = Double(max(1, app.totalBytes))
            HStack(spacing: 1) {
                ForEach(kinds, id: \.self) { kind in
                    Rectangle()
                        .fill(Self.color(for: kind))
                        .frame(width: max(1.5, (geo.size.width - gaps) * Double(app.bytes(for: kind)) / total))
                }
            }
            .frame(width: geo.size.width, alignment: .leading)
            .background(SweepitColor.track)
            .clipShape(Capsule())
        }
        .frame(height: 6)
        // The same numbers are listed as text below.
        .accessibilityHidden(true)
    }
}

/// One folder in the expanded breakdown: location, abbreviated path, size and a Finder reveal.
private struct AppFolderLine: View {
    let folder: AppFolder
    let onReveal: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.location.title)
                    .font(.callout)
                Text(Self.abbreviated(folder.path))
                    .font(.subheadline)
                    .foregroundStyle(SweepitColor.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder.path)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onReveal) {
                Image(systemName: "folder")
                    .font(.callout)
                    .foregroundStyle(SweepitColor.muted)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Reveal in Finder")
            .accessibilityLabel("Reveal \(folder.location.title) in Finder")

            Text(ByteFormatting.adaptive(from: folder.bytes))
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(SweepitColor.muted)
                .fixedSize()
        }
        .padding(.leading, 13)
    }

    static func abbreviated(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
