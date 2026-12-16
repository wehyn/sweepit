import SweepitCore
import SwiftUI

/// Expanded body of the storage card's "30d trend" toggle.
struct FreeSpaceTrendSection: View {
    let trend: FreeSpaceTrend

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if trend.canDrawLine {
                FreeSpaceTrendChart(trend: trend, tint: SweepitColor.safe)
                    .frame(height: 88)
            }

            HStack(spacing: 6) {
                Image(systemName: summaryIcon)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(SweepitColor.safe)
                Text(trend.summary)
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                Spacer(minLength: 4)
                if !trend.canDrawLine {
                    Text("Free space is recorded after each scan")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.top, 1)
    }

    private var summaryIcon: String {
        guard let delta = trend.deltaBytes, abs(delta) >= FreeSpaceTrend.noChangeBytes else {
            return "chart.xyaxis.line"
        }
        return delta < 0 ? "arrow.down.right" : "arrow.up.right"
    }
}
