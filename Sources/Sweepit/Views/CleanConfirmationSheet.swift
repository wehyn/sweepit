import AppKit
import SweepitCore
import SwiftUI

/// Confirmation sheet showing exact targets, risk badges, running-app warnings,
/// and live cleaning progress before executing the single validated delete path.
struct CleanConfirmationSheet: View {
    let items: [ScanItem]
    let trashReviewItems: Bool
    let runningAppConflicts: [RunningAppConflict]
    let isCleaning: Bool
    let progress: ReclaimProgress?
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @State private var copied = false

    private var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.bytes }
    }

    private var reviewBytes: Int64 {
        items.filter { $0.risk == .review }.reduce(0) { $0 + $1.bytes }
    }

    private var hasAdminItems: Bool {
        items.contains(where: \.requiresAdmin)
    }

    private var conflictByItemID: [String: [RunningAppConflict]] {
        Dictionary(grouping: runningAppConflicts, by: \.itemID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Confirm clean · \(ByteFormatting.string(from: totalBytes))")
                    .font(.system(size: 15, weight: .semibold))
                Text(subtitleText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !runningAppConflicts.isEmpty {
                runningAppBanner
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Divider()
                                .padding(.leading, 10)
                        }
                        itemRow(item)
                    }
                }
            }
            .frame(maxHeight: 245)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(SweepitColor.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(SweepitColor.hairline, lineWidth: 0.5)
            )

            if isCleaning {
                cleaningProgressBar
            } else {
                safetyFootnote
            }

            HStack(spacing: 8) {
                Button(copied ? "Copied!" : "Copy plan") {
                    copyPlanToPasteboard()
                }
                .buttonStyle(.link)
                .font(.system(size: 12, weight: .medium))
                .disabled(isCleaning)

                Spacer()

                Button("Cancel", action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(isCleaning)
                    .keyboardShortcut(.cancelAction)

                Button(action: onConfirm) {
                    HStack(spacing: 6) {
                        if isCleaning {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(primaryButtonTitle)
                            .monospacedDigit()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(SweepitColor.safeButton)
                .controlSize(.regular)
                .disabled(isCleaning || items.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 416)
    }

    private var runningAppBanner: some View {
        let names = Array(Set(runningAppConflicts.map(\.displayName))).sorted()
        let appList = names.prefix(3).joined(separator: ", ")
        let suffix = names.count > 3 ? " and \(names.count - 3) more" : ""

        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(SweepitColor.review)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text("Running apps detected")
                    .font(.system(size: 11.5, weight: .semibold))
                Text("\(appList)\(suffix) \(names.count == 1 ? "is" : "are") currently running. Active app caches will be skipped safely.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(SweepitColor.review.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(SweepitColor.review.opacity(0.28), lineWidth: 0.5)
        )
    }

    private func itemRow(_ item: ScanItem) -> some View {
        let itemConflicts = conflictByItemID[item.id] ?? []
        let badge = riskBadge(for: item)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(item.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)

                Text(badge.label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(badge.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule().fill(badge.color.opacity(0.15))
                    )

                if item.requiresAdmin {
                    HStack(spacing: 2) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 8.5))
                        Text("Admin")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(SweepitColor.controlFill))
                }

                if !itemConflicts.isEmpty {
                    Text(item.children.isEmpty ? "Running · will skip" : "\(itemConflicts.count) running")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(SweepitColor.review)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(SweepitColor.review.opacity(0.14)))
                }

                Spacer()

                Text(ByteFormatting.string(from: item.bytes))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
            }

            Text(actionDescription(for: item))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            ForEach(item.targetPaths.prefix(3), id: \.self) { path in
                Text(abbreviatedPath(path))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if item.targetPaths.count > 3 {
                Text("+\(item.targetPaths.count - 3) more paths")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var cleaningProgressBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(progress?.currentItemTitle.isEmpty == false ? "Cleaning \(progress!.currentItemTitle)…" : "Finishing up…")
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                Spacer()
                if let progress, progress.bytesFreedSoFar > 0 {
                    Text("Freed \(ByteFormatting.string(from: progress.bytesFreedSoFar))")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(SweepitColor.safe)
                }
            }
            if let progress, progress.totalTargets > 0 {
                ProgressView(
                    value: Double(min(progress.completedTargets, progress.totalTargets)),
                    total: Double(progress.totalTargets)
                )
                .tint(SweepitColor.safe)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(SweepitColor.safe)
            }
        }
    }

    private var safetyFootnote: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 11))
                .foregroundStyle(SweepitColor.safe)
            Text(hasAdminItems
                 ? "Every path is verified before removal. Protected roots & symlinks are blocked. Admin items prompt once."
                 : "Every path is verified before removal. Protected roots & symlinks are blocked and all runs are logged.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var primaryButtonTitle: String {
        if isCleaning {
            return "Freeing…"
        }
        return "Free \(ByteFormatting.string(from: totalBytes))"
    }

    private var subtitleText: String {
        if reviewBytes > 0 {
            if trashReviewItems {
                return "Review items (\(ByteFormatting.string(from: reviewBytes))) move to Trash so you can put them back. Safe caches rebuild automatically."
            }
            return "Review items (\(ByteFormatting.string(from: reviewBytes))) will be removed directly (Trash review items is off in Settings)."
        }
        return "Safe caches and temporary files will be cleared while preserving system container folders."
    }

    private func riskBadge(for item: ScanItem) -> (label: String, color: Color) {
        switch item.risk {
        case .safe:
            return ("Safe", SweepitColor.safe)
        case .review:
            return (trashReviewItems ? "Trash" : "Review", SweepitColor.review)
        case .manual:
            return ("macOS", .secondary)
        }
    }

    private func actionDescription(for item: ScanItem) -> String {
        if item.risk == .review {
            if item.requiresAdmin {
                return trashReviewItems
                    ? "User devices move to Trash · system images require admin approval"
                    : "Clears contents · system images require admin approval"
            }
            return trashReviewItems
                ? "Moves to Trash (recoverable)"
                : "Deletes permanently"
        }
        if !item.children.isEmpty {
            let count = item.children.count
            return count == 1 ? "Removes 1 selected cache folder" : "Removes \(count) selected cache folders"
        }
        if item.id == "user-logs" {
            return "Removes old log files · preserves ~/Library/Logs"
        }
        return "Clears contents · preserves container folder"
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func copyPlanToPasteboard() {
        let lines = items.flatMap { item in
            [
                "# \(item.title) (\(ByteFormatting.string(from: item.bytes)) · \(riskBadge(for: item).label) · \(actionDescription(for: item)))"
            ] + item.targetPaths.map { "  \($0)" }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
