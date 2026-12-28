import AppKit
import SweepitCore
import SwiftUI

/// Wording and an optional per-path picker for non-Clean uses of the sheet (Explore → Apps).
struct ConfirmationContext {
    /// Every candidate path, ticked or not; the plan's items hold only the ticked ones.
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

/// Last step before anything is removed: every target with its size, risk badges and running-app warnings.
/// App actions also show their progress here; a normal clean reports it in the Clean bar.
struct CleanConfirmationSheet: View {
    let plan: CleanPlan
    let isCleaning: Bool
    let progress: ReclaimProgress?
    var context: ConfirmationContext?
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @State private var copied = false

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

            if !plan.conflicts.isEmpty {
                runningAppBanner
            }

            VStack(alignment: .leading, spacing: SweepitTokens.stackGap) {
                if context?.pathPicker == nil { SectionCaption(text: countText) }
                targetList
            }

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
                } else if plan.items.isEmpty, !plan.conflicts.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Everything selected is in use")
                            .font(.body.weight(.medium))
                        Text("Close the owning apps, then open Clean again to include these items.")
                            .font(.subheadline)
                            .foregroundStyle(SweepitColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(SweepitTokens.cardPadding)
                } else {
                    ForEach(Array(plan.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { RowDivider(leading: SweepitTokens.cardPadding) }
                        itemHeader(item)
                        // Not in one view with the header, so only the rows on screen are built.
                        ForEach(targets(of: item)) { targetRow($0) }
                        Color.clear.frame(height: 8)
                    }
                }
            }
        }
        // As tall as its rows, up to a limit, so a short list leaves no empty card.
        .frame(maxHeight: 280)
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
            .disabled(isCleaning || plan.targetCount == 0)
            .keyboardShortcut(.defaultAction)
        }
    }

    private var runningAppBanner: some View {
        let names = Array(Set(plan.conflicts.map(\.displayName))).sorted()
        let targetList = names.prefix(3).joined(separator: ", ")
        let suffix = names.count > 3 ? " and \(names.count - 3) more" : ""

        return NoticeCard(
            systemImage: "exclamationmark",
            color: SweepitColor.review,
            title: "Items in use hidden",
            message: "In use: \(targetList)\(suffix). Close the owning apps or processes, then open Clean again to include them."
        ) { EmptyView() }
    }

    private func itemHeader(_ item: ScanItem) -> some View {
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
                Spacer(minLength: 4)
                RowValue(text: ByteFormatting.string(from: item.bytes))
            }

            Text(actionDescription(for: item))
                .font(.subheadline)
                .foregroundStyle(SweepitColor.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, SweepitTokens.cardPadding)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    /// One path of an item. Only folders found one by one have a size of their own.
    private struct Target: Identifiable {
        let path: String
        var bytes: Int64?
        var id: String { path }
    }

    private func targets(of item: ScanItem) -> [Target] {
        guard !item.children.isEmpty else { return item.targetPaths.map { Target(path: $0) } }
        return item.children.map { Target(path: $0.path, bytes: $0.bytes) }
    }

    private func targetRow(_ target: Target) -> some View {
        HStack(spacing: 8) {
            pathText(target.path)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let bytes = target.bytes {
                Text(ByteFormatting.adaptive(from: bytes))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(SweepitColor.muted)
                    .fixedSize()
            }
        }
        .padding(.horizontal, SweepitTokens.cardPadding)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func pathText(_ path: String) -> some View {
        Text(abbreviatedPath(path))
            .font(.system(.subheadline, design: .monospaced))
            .foregroundStyle(SweepitColor.muted)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(path)
    }

    private var selectedPaths: Set<String> {
        Set(plan.items.flatMap(\.targetPaths))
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
        .padding(.vertical, 10)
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
            Text(context?.footnote ?? "Every path is checked before removal, and protected folders and symlinks are refused. All runs are logged.\(plan.requiresAdmin ? " Admin items ask for your password once." : "")")
                .font(.subheadline)
                .foregroundStyle(SweepitColor.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied ? "Copied" : "Copy Plan") { copyPlanToPasteboard() }
                .linkButton()
                .disabled(plan.targetCount == 0)
                .fixedSize()
                .help("Copy the full list of paths")
        }
    }

    private var countText: String {
        if plan.items.isEmpty, !plan.conflicts.isEmpty { return "No available items" }
        let count = plan.targetCount
        return count == 1 ? "1 file or folder" : "All \(count) files and folders"
    }

    private var titleText: String {
        if plan.items.isEmpty, !plan.conflicts.isEmpty { return "Nothing available to clean" }
        let size = ByteFormatting.string(from: plan.totalBytes)
        guard let context else { return "Clean \(size)?" }
        return "\(context.title), \(size)"
    }

    private var subtitleText: String {
        var sentences: [String] = []
        if plan.bytesDeletedForGood > 0 {
            let trashNote = plan.emptiesTrash ? ", including everything in the Trash" : ""
            sentences.append("\(ByteFormatting.string(from: plan.bytesDeletedForGood)) is deleted for good\(trashNote).")
        }
        if plan.bytesToTrash > 0 {
            sentences.append("\(ByteFormatting.string(from: plan.bytesToTrash)) goes to the Trash and takes up space until you empty it.")
        }
        return sentences.joined(separator: " ")
    }

    private func riskBadge(for item: ScanItem) -> (label: String, color: Color) {
        switch item.risk {
        case .safe:
            return ("Safe", SweepitColor.safe)
        case .review:
            return (item.movesToTrash(trashReviewItems: plan.trashReviewItems) ? "To Trash" : "Review", SweepitColor.review)
        case .manual:
            return ("macOS", SweepitColor.manual)
        }
    }

    private func actionDescription(for item: ScanItem) -> String {
        if item.isTrash {
            return "Everything in the Trash is deleted for good"
        }
        if item.risk == .review {
            guard item.movesToTrash(trashReviewItems: plan.trashReviewItems) else {
                return item.requiresAdmin ? "Deleted for good. macOS asks for your password" : "Deleted for good"
            }
            guard item.alwaysMovesToTrash else { return "Moves to the Trash" }
            return item.children.count == 1 ? "Moves 1 folder to the Trash" : "Moves \(item.children.count) folders to the Trash"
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
        let lines = plan.items.flatMap { item in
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
