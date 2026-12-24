import SweepitCore
import SwiftUI

/// Floating bar at the bottom of the panel: what is selected and the Clean button, or the progress
/// of a running clean and a Stop button.
struct ActionBarView: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 14) {
            if model.isCleaning {
                CleaningProgressView(progress: model.cleanProgress, isStopping: model.isStoppingClean)
                Button(model.isStoppingClean ? "Stopping…" : "Stop") { model.stopCleaning() }
                    .panelButton(.secondary)
                    .fixedSize()
                    .disabled(model.isStoppingClean)
                    .help("Stops after the current item. Items already cleaned stay cleaned.")
            } else {
                let selection = SelectionSummary(model: model)
                VStack(alignment: .leading, spacing: 1) {
                    Text(selection.title)
                        .font(.headline)
                        .rollingNumber(selection.title)
                    Text(selection.detail)
                        .font(.subheadline)
                        .foregroundStyle(SweepitColor.muted)
                        .minimumScaleFactor(0.96)
                        .rollingNumber(selection.detail)
                }
                .monospacedDigit()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(selection.help)
                .accessibilityElement(children: .combine)

                Button("Clean…") { model.openCleanConfirmation() }
                    .panelButton(.primary)
                    .fixedSize()
                    .disabled(selection.isEmpty)
            }
        }
        .padding(.leading, 22)
        .padding(.trailing, 14)
        .smoothly(model.isCleaning)
        .frame(height: SweepitTokens.actionBarHeight)
        .barGlass(in: Capsule())
    }
}

/// Wording for the current selection.
@MainActor
private struct SelectionSummary {
    let title: String
    let detail: String
    let help: String
    let isEmpty: Bool

    init(model: AppModel) {
        let items = model.selectedItems
        isEmpty = items.isEmpty
        guard !items.isEmpty else {
            title = "Nothing selected"
            detail = "Choose items to clean"
            help = ""
            return
        }

        title = "\(Self.size(of: items)) selected"
        let count = model.selectedLeafCount
        help = "\(count) \(count == 1 ? "item" : "items") selected"

        if case .tier(let tier) = model.page {
            let others = items.filter { $0.risk != tier }
            if let other = others.first {
                detail = "Includes \(Self.size(of: others)) from \(other.risk.shortTitle)"
                return
            }
        }

        // Same rule as `ReclaimEngine`: only Review items can go to the Trash, where they still
        // take up space. Emptying the Trash is a Safe item, so it counts as freed.
        let trashed = items.filter { $0.risk == .review && (model.trashReviewItems || $0.alwaysMovesToTrash) }
        let freedBytes = items.reduce(0) { $0 + $1.bytes } - trashed.reduce(0) { $0 + $1.bytes }
        var parts: [String] = []
        if freedBytes > 0 {
            parts.append("\(ByteFormatting.string(from: model.volume.availableBytes + freedBytes)) free after")
        }
        if !trashed.isEmpty {
            parts.append("\(Self.size(of: trashed)) to the Trash")
        }
        detail = parts.joined(separator: ", ")
    }

    private static func size(of items: [ScanItem]) -> String {
        ByteFormatting.string(from: items.reduce(0) { $0 + $1.bytes })
    }
}

private struct CleaningProgressView: View {
    let progress: ReclaimProgress?
    let isStopping: Bool

    private var title: String {
        if isStopping { return "Finishing the current item…" }
        guard let name = progress?.currentItemTitle, !name.isEmpty else { return "Finishing up…" }
        return "Cleaning \(name)…"
    }

    private var fraction: Double {
        guard let progress, progress.totalTargets > 0 else { return 0 }
        return Double(progress.completedTargets) / Double(progress.totalTargets)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.headline)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let progress, progress.bytesFreedSoFar > 0 {
                    Text("\(ByteFormatting.string(from: progress.bytesFreedSoFar)) removed")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(SweepitColor.muted)
                        .fixedSize()
                }
            }
            .lineLimit(1)
            LevelBar(fraction: fraction)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}
