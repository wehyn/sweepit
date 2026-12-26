import SweepitCore
import SwiftUI

/// Free-space trend and the history of clean runs recorded by `OperationLogStore`.
struct ActivityPageView: View {
    @Bindable var model: AppModel

    @State private var expandedRunIDs: Set<UUID> = []
    @State private var isConfirmingClear = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animation: Animation? {
        reduceMotion ? nil : PanelMotion.smooth
    }

    var body: some View {
        PanelPageScaffold(title: "Activity", subtitle: "Recent cleanups and free space") {
            FreeSpaceTrendSection(trend: model.insights.trend)

            SectionCaption(text: totals) {
                HStack(spacing: 14) {
                    Button("Show log") { model.revealOperationLogInFinder() }
                        .help("Show operations.jsonl, the file where Sweepit keeps this history")
                    if !model.operationHistory.isEmpty {
                        Button("Clear log…") {
                            withAnimation(animation) { isConfirmingClear = true }
                        }
                        .disabled(isConfirmingClear)
                    }
                }
                .buttonStyle(.link)
                .fixedSize()
            }

            if isConfirmingClear {
                clearConfirmation
            }

            if model.operationHistory.isEmpty {
                PanelMessage(
                    systemImage: "clock",
                    color: SweepitColor.activity,
                    title: "No cleanups yet",
                    message: "When you clean, every file path and result is listed here. The log stays on your Mac."
                )
                .sweepitCard(padding: 0)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(model.operationHistory) { run in
                        CleanRunCard(run: run, isExpanded: expandedRunIDs.contains(run.id)) {
                            withAnimation(animation) { toggle(run.id) }
                        }
                    }
                }
            }
        }
        .onChange(of: model.operationHistory.first?.id, initial: true) { _, latest in
            if let latest { expandedRunIDs.insert(latest) }
        }
    }

    private var totals: String {
        let runs = model.operationHistory
        guard !runs.isEmpty else { return "Cleanups" }
        // Never added together: emptying the Trash frees what an earlier run moved there.
        let totals = ReclaimTotals(runs: runs)
        var parts: [String] = []
        if totals.bytesFreedNow > 0 { parts.append("\(ByteFormatting.string(from: totals.bytesFreedNow)) freed") }
        if totals.bytesStillInTrash > 0 {
            parts.append("\(ByteFormatting.string(from: totals.bytesStillInTrash)) moved to the Trash")
        }
        guard !parts.isEmpty else { return "\(runs.count) \(runs.count == 1 ? "cleanup" : "cleanups")" }
        return parts.joined(separator: ", ")
    }

    private var clearConfirmation: some View {
        NoticeCard(
            systemImage: "trash",
            color: SweepitColor.review,
            title: "Clear the log?",
            message: "This removes the history and its marks on the chart. Your files are not touched."
        ) {
            HStack(spacing: 6) {
                Button("Cancel") {
                    withAnimation(animation) { isConfirmingClear = false }
                }
                Button("Clear") {
                    withAnimation(animation) {
                        model.clearOperationLog()
                        isConfirmingClear = false
                    }
                }
            }
            .panelButton(.row)
        }
    }

    private func toggle(_ id: UUID) {
        if expandedRunIDs.remove(id) == nil {
            expandedRunIDs.insert(id)
        }
    }
}

// MARK: - One run

/// Summary row of a clean run that opens to show every path and its result.
private struct CleanRunCard: View {
    let run: ReclaimRunSummary
    let isExpanded: Bool
    let onToggle: () -> Void

    var body: some View {
        RowGroup {
            Button(action: onToggle) { summaryRow }
                .buttonStyle(RowButtonStyle())
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                .help(isExpanded ? "Hide details" : "Show details")

            if isExpanded {
                // Lazy because one run can cover hundreds of paths.
                let partlyRemoved = run.partlyRemovedTargetKeys
                LazyVStack(spacing: 0) {
                    ForEach(run.outcomes) { outcome in
                        RowDivider(leading: SweepitTokens.cardPadding)
                        CleanOutcomeRow(outcome: outcome, isPartlyRemoved: partlyRemoved.contains(outcome.targetKey))
                    }
                }
            }
        }
    }

    private var summaryRow: some View {
        let counts = run.targetCounts.text(deleted: "deleted")
        return HStack(spacing: 12) {
            TileIcon(systemImage: icon.symbol, color: icon.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(run.freedSummary ?? "Nothing removed")
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                dateLine
                    .font(.subheadline)
                    .lineLimit(1)
                if !counts.isEmpty {
                    Text(counts)
                        .font(.subheadline)
                        .foregroundStyle(SweepitColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .monospacedDigit()
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            RowChevron()
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
        }
        .padding(.horizontal, SweepitTokens.cardPadding)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private var dateLine: Text {
        let date = Text(run.startedAt.formatted(date: .abbreviated, time: .shortened))
            .foregroundStyle(SweepitColor.muted)
        guard run.wasStopped else { return date }
        let stopped = Text("Stopped").fontWeight(.medium).foregroundStyle(SweepitColor.warningText)
        let separator = Text(" · ").foregroundStyle(SweepitColor.muted)
        return Text("\(stopped)\(separator)\(date)")
    }

    private var icon: (symbol: String, color: Color) {
        if run.failedCount > 0 { return ("exclamationmark", SweepitColor.critical) }
        if run.wasStopped { return ("stop.fill", SweepitColor.review) }
        return run.cleanedCount > 0 ? ("checkmark", SweepitColor.safe) : ("minus", SweepitColor.manual)
    }
}

// MARK: - One path

private struct CleanOutcomeRow: View {
    let outcome: ReclaimTargetOutcome
    /// Something in this folder was removed and something was not.
    let isPartlyRemoved: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(outcome.itemTitle)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if outcome.bytesFreed > 0 {
                    Text(ByteFormatting.string(from: outcome.bytesFreed))
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                        .fixedSize()
                }
            }

            Text(abbreviatedPath)
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(SweepitColor.muted)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(outcome.path)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(result.color).frame(width: 6, height: 6)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                Text(resultText)
                    .font(.subheadline)
                    .foregroundStyle(outcome.disposition == .failed ? SweepitColor.warningText : SweepitColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, SweepitTokens.cardPadding)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private var result: (label: String, color: Color) {
        if outcome.wasStoppedByUser { return ("Not cleaned", SweepitColor.manual) }
        return switch outcome.disposition {
        case .deleted: ("Deleted", SweepitColor.safe)
        case .trashed: ("Moved to the Trash", SweepitColor.review)
        case .skipped: ("Skipped", SweepitColor.manual)
        case .failed: ("Failed", SweepitColor.critical)
        }
    }

    private var resultText: String {
        if outcome.wasStoppedByUser {
            return isPartlyRemoved ? "You stopped part-way. The rest is still there." : "Not cleaned. You stopped before this one."
        }
        guard let reason = outcome.reason, !reason.isEmpty else { return result.label }
        // Most skip reasons already start with "Skipped".
        return reason.hasPrefix(result.label) ? reason : "\(result.label): \(reason)"
    }

    private var abbreviatedPath: String {
        (outcome.path as NSString).abbreviatingWithTildeInPath
    }
}
