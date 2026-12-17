import SweepitCore
import SwiftUI

/// "Free up…" menu. Picking a target only changes the selection; cleaning still needs the
/// confirmation sheet.
struct FreeUpPlannerMenu: View {
    @Bindable var model: AppModel

    var body: some View {
        Menu("Free up…") {
            ForEach(FreeUpPlanner.presetTargetsGB, id: \.self) { gigabytes in
                Button("\(gigabytes) GB") {
                    model.applyFreeUpPlan(targetGB: gigabytes)
                }
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(SweepitColor.safe)
        .disabled(!model.canPlanFreeUp)
        .help("Select the least costly items that free a target amount")
    }
}

/// "Auto-selected N items · Reset" line shown after a plan, until the selection is edited.
struct FreeUpPlanStatusView: View {
    let status: FreeUpPlanStatus
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: status.shortfallBytes > 0 ? "exclamationmark.circle" : "wand.and.stars")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(status.shortfallBytes > 0 ? SweepitColor.review : SweepitColor.safe)
            Text(message)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("·")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Button("Reset", action: onReset)
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(SweepitColor.safe)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
    }

    private var message: String {
        let noun = status.selectedCount == 1 ? "item" : "items"
        let base = "Auto-selected \(status.selectedCount) \(noun)"
        guard status.shortfallBytes > 0 else { return base }
        let short = ByteFormatting.string(from: status.shortfallBytes)
        let target = ByteFormatting.string(from: status.targetBytes)
        return "\(base) · \(short) short of \(target)"
    }
}
