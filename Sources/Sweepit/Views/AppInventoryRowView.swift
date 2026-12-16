import AppKit
import SweepitCore
import SwiftUI

/// One installed app: icon, name, last used, App/Data/Caches bar and total. Expands to show every
/// folder with its path, plus the cache-clear action.
struct AppInventoryRowView: View {
    let app: InstalledApp
    let largestBytes: Int64
    let isExpanded: Bool
    let isRunning: Bool
    let cacheBlock: AppActionBlock?
    let uninstallBlock: AppActionBlock?
    let isBusy: Bool
    let onToggleExpand: () -> Void
    let onClearCache: () -> Void
    let onUninstall: () -> Void
    let onReveal: (String) -> Void

    @State private var isHovered = false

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
        HStack(spacing: 9) {
            Image(nsImage: ScanIconProvider.fileIcon(forPath: app.bundlePath))
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(app.displayName)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    if isRunning {
                        Circle()
                            .fill(SweepitColor.safe)
                            .frame(width: 5, height: 5)
                            .help("Running")
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                Text(Self.lastUsedText(app.lastUsed))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                AppSizeBar(app: app, largestBytes: largestBytes)
                    .frame(height: 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggleExpand)

            Text(app.isSized ? ByteFormatting.string(from: app.totalBytes) : "Sizing…")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(app.isSized ? .primary : .secondary)

            Button(action: onUninstall) {
                Image(systemName: "trash")
                    .font(.system(size: 11.5))
                    .foregroundStyle(uninstallBlock == nil ? Color.secondary : Color.secondary.opacity(0.45))
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isHovered ? SweepitColor.controlFill : .clear)
                    )
            }
            .buttonStyle(.plain)
            .disabled(isBusy || !app.isSized)
            .help(uninstallBlock?.message ?? "Uninstall \(app.displayName)…")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7.5)
        .background(isHovered ? SweepitColor.cardFill : .clear)
        .onHover { isHovered = $0 }
    }

    // MARK: - Expanded detail

    private var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isRunning {
                notice(
                    icon: "exclamationmark.triangle.fill",
                    color: SweepitColor.review,
                    text: "\(app.displayName) is running. Quit it to clear its cache or uninstall it."
                )
            } else if let reason = app.removability.reason {
                notice(icon: "lock.fill", color: .secondary, text: "Sweepit can't uninstall this app. \(reason)")
            }

            ForEach(AppStorageKind.allCases, id: \.self) { kind in
                kindGroup(kind)
            }

            HStack(spacing: 8) {
                Text([app.bundleID, app.version.map { "v\($0)" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if app.cacheBytes > 0 {
                    Button("Clear \(ByteFormatting.string(from: app.cacheBytes)) cache", action: onClearCache)
                        .buttonStyle(.bordered)
                        .tint(SweepitColor.safeButton)
                        .controlSize(.small)
                        .disabled(cacheBlock != nil || isBusy)
                        .help(cacheBlock?.message ?? "Caches rebuild automatically")
                }
            }
        }
        .padding(.leading, 42)
        .padding(.trailing, 11)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.025))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(SweepitColor.hairline)
                .frame(height: 0.5)
        }
    }

    @ViewBuilder
    private func kindGroup(_ kind: AppStorageKind) -> some View {
        let folders: [AppFolder] = switch kind {
        case .app: [app.bundleFolder]
        case .data: app.dataFolders.sorted { $0.bytes > $1.bytes }
        case .caches: app.cacheFolders.sorted { $0.bytes > $1.bytes }
        }
        if !folders.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(AppSizeBar.color(for: kind))
                        .frame(width: 7, height: 7)
                    Text(kind.title)
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    Text(ByteFormatting.adaptive(from: app.bytes(for: kind)))
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                }
                ForEach(folders) { folder in
                    AppFolderLine(folder: folder, onReveal: { onReveal(folder.path) })
                }
            }
        }
    }

    private func notice(icon: String, color: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(color)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color.opacity(0.1)))
    }

    static func lastUsedText(_ date: Date?) -> String {
        guard let date else { return "Last used: Unknown" }
        let days = Int(Date().timeIntervalSince(date) / 86_400)
        if days < 1 { return "Last used today" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return "Last used \(formatter.localizedString(for: date, relativeTo: Date()))"
    }
}

/// Thin App (grey) / Data (lighter grey) / Caches (emerald) bar, scaled against the largest app.
struct AppSizeBar: View {
    let app: InstalledApp
    let largestBytes: Int64

    static func color(for kind: AppStorageKind) -> Color {
        switch kind {
        case .app: SweepitColor.kept
        case .data: SweepitColor.keptSecondary
        case .caches: SweepitColor.safe
        }
    }

    var body: some View {
        GeometryReader { geo in
            let total = Double(max(1, app.totalBytes))
            let filled = app.isSized
                ? max(4, geo.size.width * min(1, Double(app.totalBytes) / Double(max(1, largestBytes))))
                : 0
            HStack(spacing: 1) {
                ForEach(AppStorageKind.allCases, id: \.self) { kind in
                    let bytes = app.bytes(for: kind)
                    if bytes > 0 {
                        Rectangle()
                            .fill(Self.color(for: kind))
                            .frame(width: max(1.5, filled * Double(bytes) / total))
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(width: geo.size.width, alignment: .leading)
            .background(SweepitColor.track)
            .clipShape(Capsule())
        }
    }
}

/// One folder in the expanded breakdown: location, abbreviated path, size and a Finder reveal.
private struct AppFolderLine: View {
    let folder: AppFolder
    let onReveal: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(folder.location.title)
                    .font(.system(size: 11))
                Text(Self.abbreviated(folder.path))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isHovered {
                Button(action: onReveal) {
                    Image(systemName: "folder")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(SweepitColor.controlFill))
                }
                .buttonStyle(.plain)
                .help("Reveal in Finder")
            }

            Text(ByteFormatting.adaptive(from: folder.bytes))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 12)
        .onHover { isHovered = $0 }
    }

    static func abbreviated(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
