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

/// Last step before anything is removed: exact targets, risk badges and running-app warnings.
/// App actions also show their progress here; a normal clean reports it in the Clean bar.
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

    /// Same rule as `ReclaimEngine`: only Review items can go to the Trash.
    private func movesToTrash(_ item: ScanItem) -> Bool {
        item.risk == .review && (trashReviewItems || item.alwaysMovesToTrash)
    }

    private var trashedBytes: Int64 {
        items.filter(movesToTrash).reduce(0) { $0 + $1.bytes }
    }

    private var deletedBytes: Int64 {
        totalBytes - trashedBytes
    }

    private var hasAdminItems: Bool {
        items.contains(where: \.requiresAdmin)
    }

    private var conflictByItemID: [String: [RunningAppConflict]] {
        Dictionary(grouping: runningAppConflicts, by: \.itemID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(titleText)
                    .font(.title2.weight(.bold))
                    .monospacedDigit()
                    .accessibilityAddTraits(.isHeader)
                Text(context?.subtitle ?? subtitleText)
                    .font(.callout)
                    .foregroundStyle(SweepitColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, SweepitTokens.headingInset)

            if !runningAppConflicts.isEmpty {
                runningAppBanner
            }

            targetList

            Group {
                if isCleaning {
                    progressView
                } else {
                    footnote
                }
            }
            .padding(.horizontal, SweepitTokens.headingInset)

            buttons
        }
        .padding(20)
        .frame(width: 400)
    }

    private var targetList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if let picker = context?.pathPicker {
                    ForEach(Array(picker.candidates.enumerated()), id: \.element.id) { index, child in
                        if index > 0 { RowDivider(leading: SweepitTokens.cardPadding) }
                        pathPickerRow(child, picker: picker)
                    }
                } else {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { RowDivider(leading: SweepitTokens.cardPadding) }
                        itemRow(item)
                    }
                }
            }
        }
        // As tall as its rows, up to a limit, so a short list leaves no empty card.
        .frame(maxHeight: 230)
        .fixedSize(horizontal: false, vertical: true)
        .sweepitCard(padding: 0)
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button(action: onCancel) {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .panelButton(.secondary)
            .disabled(isCleaning)
            .keyboardShortcut(.cancelAction)

            Button(action: onConfirm) {
                Text(isCleaning ? context?.progressVerb ?? "Cleaning…" : context?.confirmVerb ?? "Clean")
                    .frame(maxWidth: .infinity)
            }
            .panelButton(.primary)
            .disabled(isCleaning || totalTargetCount == 0)
            .keyboardShortcut(.defaultAction)
        }
    }

    private var runningAppBanner: some View {
        let names = Array(Set(runningAppConflicts.map(\.displayName))).sorted()
        let appList = names.prefix(3).joined(separator: ", ")
        let suffix = names.count > 3 ? " and \(names.count - 3) more" : ""

        return NoticeCard(
            systemImage: "exclamationmark",
            color: SweepitColor.review,
            title: "Some items are in use",
            message: "\(appList)\(suffix) \(names.count == 1 ? "is" : "are") open and will be skipped, so less may be cleaned."
        ) { EmptyView() }
    }

    private func itemRow(_ item: ScanItem) -> some View {
        let itemConflicts = conflictByItemID[item.id] ?? []
        let badge = riskBadge(for: item)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(item.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                BadgeText(badge.label, color: badge.color)
                if item.requiresAdmin {
                    BadgeText("Admin", systemImage: "lock.fill", color: SweepitColor.manual)
                }
                if !itemConflicts.isEmpty {
                    let skipsAll = item.children.isEmpty || itemConflicts.count == item.children.count
                    BadgeText(skipsAll ? "Open, will skip" : "\(itemConflicts.count) open", color: SweepitColor.review)
                }
                Spacer(minLength: 4)
                RowValue(text: ByteFormatting.string(from: item.bytes))
            }

            Text(actionDescription(for: item))
                .font(.subheadline)
                .foregroundStyle(SweepitColor.muted)

            ForEach(item.targetPaths.prefix(3), id: \.self) { path in
                pathText(path)
            }
            if item.targetPaths.count > 3 {
                Text("and \(item.targetPaths.count - 3) more. Copy Plan lists them all.")
                    .font(.subheadline)
                    .foregroundStyle(SweepitColor.muted)
            }
        }
        .padding(.horizontal, SweepitTokens.cardPadding)
        .padding(.vertical, 10)
    }

    private func pathText(_ path: String) -> some View {
        Text(abbreviatedPath(path))
            .font(.system(.subheadline, design: .monospaced))
            .foregroundStyle(SweepitColor.muted)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(path)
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

        return HStack(spacing: 10) {
            TickBox(title: child.title, state: isSelected ? .all : .none) { picker.onToggle(child) }
                .disabled(isLocked || isCleaning)
                .help(isLocked ? "The app itself is always removed" : (isSelected ? "Keep this item" : "Remove this item"))

            VStack(alignment: .leading, spacing: 2) {
                Text(child.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                pathText(child.path)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            RowValue(text: ByteFormatting.adaptive(from: child.bytes))
        }
        .opacity(isSelected ? 1 : 0.7)
        .padding(.horizontal, SweepitTokens.cardPadding)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture {
            if !isLocked && !isCleaning {
                picker.onToggle(child)
            }
        }
    }

    private var progressView: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(progress.flatMap { $0.currentItemTitle.isEmpty ? nil : "\($0.currentItemTitle)…" } ?? "Finishing up…")
                .font(.callout.weight(.medium))
                .lineLimit(1)
            LevelBar(fraction: progress.map { Double($0.completedTargets) / Double(max(1, $0.totalTargets)) } ?? 0)
        }
    }

    private var footnote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(context?.footnote ?? "Every path is checked before removal, and protected folders and symlinks are refused. All runs are logged.\(hasAdminItems ? " Admin items ask for your password once." : "")")
                .font(.subheadline)
                .foregroundStyle(SweepitColor.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied ? "Copied" : "Copy Plan") { copyPlanToPasteboard() }
                .buttonStyle(.link)
                .fixedSize()
                .help("Copy the full list of paths")
        }
    }

    private var titleText: String {
        let size = ByteFormatting.string(from: totalBytes)
        guard let context else { return "Clean \(size)?" }
        return "\(context.title), \(size)"
    }

    private var subtitleText: String {
        var sentences: [String] = []
        if deletedBytes > 0 {
            sentences.append("\(ByteFormatting.string(from: deletedBytes)) is deleted for good.")
        }
        if trashedBytes > 0 {
            sentences.append("\(ByteFormatting.string(from: trashedBytes)) goes to the Trash and takes up space until you empty it.")
        }
        return sentences.joined(separator: " ")
    }

    private func riskBadge(for item: ScanItem) -> (label: String, color: Color) {
        switch item.risk {
        case .safe:
            return ("Safe", SweepitColor.safe)
        case .review:
            return (trashReviewItems || item.alwaysMovesToTrash ? "To Trash" : "Review", SweepitColor.review)
        case .manual:
            return ("macOS", SweepitColor.manual)
        }
    }

    private func actionDescription(for item: ScanItem) -> String {
        if item.risk == .review {
            if item.alwaysMovesToTrash {
                let count = item.children.count
                let folders = count == 1 ? "1 build folder" : "\(count) build folders"
                return "Moves \(folders) to the Trash"
            }
            if item.requiresAdmin {
                return trashReviewItems
                    ? "User devices go to the Trash. System images need admin approval"
                    : "Clears the contents. System images need admin approval"
            }
            return trashReviewItems
                ? "Moves to the Trash"
                : "Deleted for good"
        }
        if !item.children.isEmpty {
            let count = item.children.count
            return count == 1 ? "Removes 1 selected cache folder" : "Removes \(count) selected cache folders"
        }
        if item.id == "user-logs" {
            return "Removes old log files and keeps ~/Library/Logs"
        }
        return "Clears the contents and keeps the folder"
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

/// Small flat label such as "Safe" or "To Trash". Text stays in the primary colour for contrast.
private struct BadgeText: View {
    let text: String
    let systemImage: String?
    let color: Color

    init(_ text: String, systemImage: String? = nil, color: Color) {
        self.text = text
        self.systemImage = systemImage
        self.color = color
    }

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage).font(.caption2)
            }
            Text(text).font(.subheadline.weight(.medium))
        }
        .fixedSize()
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(color.opacity(0.24), in: Capsule())
    }
}
