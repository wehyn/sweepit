import AppKit
import SweepitCore
import SwiftUI

/// Inspectable history of local clean runs recorded by `OperationLogStore`.
struct OperationLogSheet: View {
    @Bindable var model: AppModel
    let onClose: () -> Void

    @State private var expandedRunIDs: Set<UUID> = []

    private var totalLoggedFreedBytes: Int64 {
        model.operationHistory.reduce(0) { $0 + $1.totalBytesFreed }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Operation log")
                        .font(.system(size: 15, weight: .semibold))
                    Text(headerSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                if !model.operationHistory.isEmpty {
                    Button("Clear log") {
                        model.clearOperationLog()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
            }

            if model.operationHistory.isEmpty {
                emptyStateView
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.operationHistory) { run in
                            runCard(run)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 290)
            }

            HStack {
                Button("Reveal operations.jsonl") {
                    model.revealOperationLogInFinder()
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5, weight: .medium))

                Spacer()

                Button("Done", action: onClose)
                    .buttonStyle(.borderedProminent)
                    .tint(SweepitColor.safeButton)
                    .controlSize(.regular)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 420)
        .onAppear {
            model.reloadOperationHistory()
            if let first = model.operationHistory.first {
                expandedRunIDs.insert(first.id)
            }
        }
    }

    private var headerSubtitle: String {
        let count = model.operationHistory.count
        if count == 0 {
            return "Every clean run is recorded locally on your Mac."
        }
        let runLabel = count == 1 ? "1 run" : "\(count) runs"
        return "\(runLabel) · \(ByteFormatting.string(from: totalLoggedFreedBytes)) freed total"
    }

    private var emptyStateView: some View {
        VStack(spacing: 7) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.secondary)
            Text("No clean runs logged yet")
                .font(.system(size: 13, weight: .semibold))
            Text("When you clean items from the Clean tab, every path and outcome is logged here.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 170)
        .sweepitCard(padding: 16)
    }

    private func runCard(_ run: ReclaimRunSummary) -> some View {
        let isExpanded = expandedRunIDs.contains(run.id)

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if isExpanded {
                        expandedRunIDs.remove(run.id)
                    } else {
                        expandedRunIDs.insert(run.id)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(run.totalBytesFreed > 0
                                 ? "Freed \(ByteFormatting.string(from: run.totalBytesFreed))"
                                 : "0 B freed")
                                .font(.system(size: 12.5, weight: .semibold))
                                .monospacedDigit()
                            Text("· \(run.startedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 6) {
                            if run.deletedCount > 0 {
                                summaryPill("\(run.deletedCount) deleted", color: SweepitColor.safe)
                            }
                            if run.trashedCount > 0 {
                                summaryPill("\(run.trashedCount) trashed", color: SweepitColor.review)
                            }
                            if run.skippedCount > 0 {
                                summaryPill("\(run.skippedCount) skipped", color: .secondary)
                            }
                            if run.failedCount > 0 {
                                summaryPill("\(run.failedCount) failed", color: .red)
                            }
                        }
                    }

                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                VStack(spacing: 0) {
                    ForEach(Array(run.outcomes.enumerated()), id: \.element.id) { index, outcome in
                        if index > 0 {
                            Divider()
                                .padding(.leading, 10)
                        }
                        outcomeRow(outcome)
                    }
                }
                .background(Color.primary.opacity(0.02))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(SweepitColor.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(SweepitColor.hairline, lineWidth: 0.5)
        )
    }

    private func outcomeRow(_ outcome: ReclaimTargetOutcome) -> some View {
        let badge = dispositionBadge(for: outcome.disposition)

        return VStack(alignment: .leading, spacing: 2.5) {
            HStack(spacing: 6) {
                Text(outcome.itemTitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)

                Text(badge.label)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(badge.color)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(badge.color.opacity(0.14)))

                Spacer()

                if outcome.bytesFreed > 0 {
                    Text(ByteFormatting.string(from: outcome.bytesFreed))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Text(abbreviatedPath(outcome.path))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if let reason = outcome.reason, !reason.isEmpty {
                Text(reason)
                    .font(.system(size: 10.5))
                    .foregroundStyle(outcome.disposition == .failed ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func summaryPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(color.opacity(0.13)))
    }

    private func dispositionBadge(for disposition: ReclaimDisposition) -> (label: String, color: Color) {
        switch disposition {
        case .deleted:
            ("Deleted", SweepitColor.safe)
        case .trashed:
            ("Trashed", SweepitColor.review)
        case .skipped:
            ("Skipped", .secondary)
        case .failed:
            ("Failed", .red)
        }
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
