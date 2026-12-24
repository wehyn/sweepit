import SweepitCore
import SwiftUI

/// Card with the 30-day free-space line and a one-line summary.
struct FreeSpaceTrendSection: View {
    let trend: FreeSpaceTrend

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                TileIcon(systemImage: summaryIcon, color: SweepitColor.activity)
                VStack(alignment: .leading, spacing: 1) {
                    Text(trend.summary)
                        .font(.body.weight(.medium))
                        .monospacedDigit()
                    Text(trend.canDrawLine ? "Free space over the last 30 days" : "Free space is recorded after each scan")
                        .font(.subheadline)
                        .foregroundStyle(SweepitColor.muted)
                }
                .lineLimit(1)
            }
            .accessibilityElement(children: .combine)

            if trend.canDrawLine {
                FreeSpaceTrendChart(trend: trend, tint: SweepitColor.activity)
                    .frame(height: 112)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sweepitCard()
    }

    private var summaryIcon: String {
        guard let delta = trend.deltaBytes, abs(delta) >= FreeSpaceTrend.noChangeBytes else {
            return "chart.xyaxis.line"
        }
        return delta < 0 ? "arrow.down.right" : "arrow.up.right"
    }
}
