import AppKit
import SweepitCore
import SwiftUI

/// Wording and an optional per-path picker for non-Clean uses of the sheet (Explore → Apps).
struct ConfirmationContext {
    /// Every candidate path, ticked or not; `items` holds only the ticked ones.
    struct PathPicker {
        let candidates: [ScanChildItem]
        let lockedPaths: Set<String>
        let onToggle: (ScanChildItem) -> Void
    }

    let title: String
    let subtitle: String
    let confirmVerb: String
    let progressVerb: String
    let footnote: String
    var pathPicker: PathPicker?
}

/// Confirmation sheet showing exact targets, risk badges, running-app warnings,
/// and live cleaning progress before executing the single validated delete path.
struct CleanConfirmationSheet: View {
    let items: [ScanItem]
    let trashReviewItems: Bool
    let runningAppConflicts: [RunningAppConflict]
    let isCleaning: Bool
    let progress: ReclaimProgress?
    var context: ConfirmationContext?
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
                Text("\(context?.title ?? "Confirm clean") · \(ByteFormatting.string(from: totalBytes))")
                    .font(.system(size: 15, weight: .semibold))
                Text(context?.subtitle ?? subtitleText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !runningAppConflicts.isEmpty {
                runningAppBanner
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    if let picker = context?.pathPicker {
                        ForEach(Array(picker.candidates.enumerated()), id: \.element.id) { index, child in
                            if index > 0 {
                                Divider()
                                    .padding(.leading, 10)
                            }
                            pathPickerRow(child, picker: picker)
                        }
                    } else {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            if index > 0 {
                                Divider()
                                    .padding(.leading, 10)
                            }
                            itemRow(item)
                        }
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
                .disabled(isCleaning || items.isEmpty || totalTargetCount == 0)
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
                    Text(item.children.isEmpty || itemConflicts.count == item.children.count ? "Running · will skip" : "\(itemConflicts.count) running")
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

    private var totalTargetCount: Int {
        items.reduce(0) { $0 + $1.targetPaths.count }
    }

    private var selectedPaths: Set<String> {
        Set(items.flatMap(\.targetPaths))
    }

    private func pathPickerRow(_ child: ScanChildItem, picker: ConfirmationContext.PathPicker) -> some View {
        let isLocked = picker.lockedPaths.contains(child.path)
        let isSelected = isLocked || selectedPaths.contains(child.path)

        return HStack(alignment: .top, spacing: 8) {
            Button {
                picker.onToggle(child)
            } label: {
                Image(systemName: isLocked ? "lock.square.fill" : (isSelected ? "checkmark.square.fill" : "square"))
                    .font(.system(size: 13.5))
                    .foregroundStyle(isSelected ? SweepitColor.review : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(isLocked || isCleaning)
            .help(isLocked ? "The app itself is always removed" : (isSelected ? "Keep this item" : "Remove this item"))

            VStack(alignment: .leading, spacing: 2) {
                Text(child.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                Text(abbreviatedPath(child.path))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(ByteFormatting.adaptive(from: child.bytes))
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(isSelected ? .primary : .secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture {
            if !isLocked && !isCleaning {
                picker.onToggle(child)
            }
        }
    }

    private var cleaningProgressBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(progress?.currentItemTitle.isEmpty == false ? "\(context == nil ? "Cleaning" : "Processing") \(progress!.currentItemTitle)…" : "Finishing up…")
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
            Text(context?.footnote ?? (hasAdminItems
                 ? "Every path is verified before removal. Protected roots & symlinks are blocked. Admin items prompt once."
                 : "Every path is verified before removal. Protected roots & symlinks are blocked and all runs are logged."))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var primaryButtonTitle: String {
        if isCleaning {
            return context?.progressVerb ?? "Freeing…"
        }
        return "\(context?.confirmVerb ?? "Free") \(ByteFormatting.string(from: totalBytes))"
    }

    private var subtitleText: String {
        if reviewBytes > 0 {
            if trashReviewItems || items.allSatisfy({ $0.risk != .review || $0.alwaysMovesToTrash }) {
                return "Review items (\(ByteFormatting.string(from: reviewBytes))) move to Trash so you can put them back. Safe caches rebuild automatically."
            }
            let buildNote = items.contains(where: \.alwaysMovesToTrash) ? " Project build folders still move to Trash." : ""
            return "Review items (\(ByteFormatting.string(from: reviewBytes))) will be removed directly (Trash review items is off in Settings).\(buildNote)"
        }
        return "Safe caches and temporary files will be cleared while preserving system container folders."
    }

    private func riskBadge(for item: ScanItem) -> (label: String, color: Color) {
        switch item.risk {
        case .safe:
            return ("Safe", SweepitColor.safe)
        case .review:
            return (trashReviewItems || item.alwaysMovesToTrash ? "Trash" : "Review", SweepitColor.review)
        case .manual:
            return ("macOS", .secondary)
        }
    }

    private func actionDescription(for item: ScanItem) -> String {
        if item.risk == .review {
            if item.alwaysMovesToTrash {
                let count = item.children.count
                let folders = count == 1 ? "1 build folder" : "\(count) build folders"
                return "Moves \(folders) to Trash (recoverable)"
            }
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
