import SweepitCore
import SwiftUI

/// "Free up…" menu. Picking a target only changes the selection; cleaning still needs the
/// confirmation dialog.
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
        .menuStyle(.button)
        .panelButton(.row)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!model.canPlanFreeUp)
        .help("Select the least costly items that free a target amount")
    }
}

/// "Picked N items for you" line with Reset, shown after a plan, until the selection is edited.
struct FreeUpPlanStatusView: View {
    let status: FreeUpPlanStatus
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: status.shortfallBytes > 0 ? "exclamationmark.circle" : "wand.and.stars")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(status.shortfallBytes > 0 ? SweepitColor.warningText : SweepitColor.muted)
                .accessibilityHidden(true)
            Text(message)
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(SweepitColor.muted)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Reset", action: onReset)
                .buttonStyle(.link)
                .help("Go back to your earlier selection")
        }
        .padding(.horizontal, SweepitTokens.headingInset)
        .padding(.bottom, -8)
    }

    private var message: String {
        let noun = status.selectedCount == 1 ? "item" : "items"
        let base = "Picked \(status.selectedCount) \(noun) for you"
        guard status.shortfallBytes > 0 else { return base }
        let short = ByteFormatting.string(from: status.shortfallBytes)
        let target = ByteFormatting.string(from: status.targetBytes)
        return "\(base), \(short) short of \(target)"
    }
}
