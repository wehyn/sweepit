import Charts
import SweepitCore
import SwiftUI

/// 30-day free-space line with a soft gradient fill and small clean-run markers,
/// styled like `CPULineAreaChart` (1.75 pt line, dashed gridlines, faint scale labels).
struct FreeSpaceTrendChart: View {
    let trend: FreeSpaceTrend
    let tint: Color

    /// Only the most recent markers get a text label so labels never pile up.
    private static let labelledMarkerCount = 3

    private var labelledMarkerIDs: Set<UUID> {
        Set(trend.markers.suffix(Self.labelledMarkerCount).map(\.id))
    }

    private var yDomain: ClosedRange<Double> {
        let values = trend.points.map { gigabytes($0.freeBytes) }
        let low = values.min() ?? 0
        let high = values.max() ?? 1
        let pad = max(1, (high - low) * 0.2)
        return max(0, low - pad)...(high + pad)
    }

    private var xDomain: ClosedRange<Date> {
        let now = Date()
        let start = trend.points.first?.date ?? now.addingTimeInterval(-86_400)
        let end = max(trend.points.last?.date ?? now, now)
        return start...max(end, start.addingTimeInterval(3_600))
    }

    var body: some View {
        let domain = yDomain
        Chart {
            ForEach(trend.points) { point in
                AreaMark(
                    x: .value("Date", point.date),
                    yStart: .value("Base", domain.lowerBound),
                    yEnd: .value("Free", gigabytes(point.freeBytes))
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(
                    LinearGradient(
                        stops: [
                            .init(color: tint.opacity(0.28), location: 0),
                            .init(color: tint.opacity(0.09), location: 0.65),
                            .init(color: tint.opacity(0.01), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                LineMark(
                    x: .value("Date", point.date),
                    y: .value("Free", gigabytes(point.freeBytes))
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(tint)
                .lineStyle(StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
            }

            ForEach(trend.markers) { marker in
                PointMark(
                    x: .value("Date", marker.date),
                    y: .value("Free", gigabytes(marker.freeBytes))
                )
                .symbolSize(22)
                .foregroundStyle(tint)
                .annotation(position: .top, alignment: .center, spacing: 3) {
                    if labelledMarkerIDs.contains(marker.id) {
                        Text(marker.label)
                            .font(.system(size: 8.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }
            }
        }
        .chartXScale(domain: xDomain)
        .chartYScale(domain: domain)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                    .foregroundStyle(Color.primary.opacity(0.085))
                AxisValueLabel {
                    if let gb = value.as(Double.self) {
                        Text("\(Int(gb.rounded())) GB")
                            .font(.system(size: 8.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .accessibilityLabel("Free space over the last 30 days")
        .accessibilityValue(trend.summary)
    }

    private func gigabytes(_ bytes: Int64) -> Double {
        Double(bytes) / 1_000_000_000
    }
}
