import Charts
import SweepitCore
import SwiftUI

/// 30-day free-space line with a flat fill and small clean-run markers,
/// styled like `CPULineAreaChart` (1.75 pt line, dashed gridlines, faint scale labels).
struct FreeSpaceTrendChart: View {
    let trend: FreeSpaceTrend
    let tint: Color

    /// Labels the newest markers, skipping any that would run into the label after it.
    private var labelledMarkerIDs: Set<UUID> {
        let domain = xDomain
        let minimumGap = domain.upperBound.timeIntervalSince(domain.lowerBound) * 0.34
        var ids: Set<UUID> = []
        var nextLabelDate: Date?
        for marker in trend.markers.reversed() {
            if let nextLabelDate, nextLabelDate.timeIntervalSince(marker.date) < minimumGap { continue }
            ids.insert(marker.id)
            nextLabelDate = marker.date
        }
        return ids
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
        let labelledIDs = labelledMarkerIDs
        Chart {
            ForEach(trend.points) { point in
                AreaMark(
                    x: .value("Date", point.date),
                    yStart: .value("Base", domain.lowerBound),
                    yEnd: .value("Free", gigabytes(point.freeBytes))
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(tint.opacity(0.16))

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
                .annotation(
                    position: .top,
                    spacing: 3,
                    overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))
                ) {
                    if labelledIDs.contains(marker.id) {
                        Text(marker.label)
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(SweepitColor.muted)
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
                    .font(.subheadline)
                    .foregroundStyle(SweepitColor.muted)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                    .foregroundStyle(Color.primary.opacity(0.14))
                AxisValueLabel {
                    if let gb = value.as(Double.self) {
                        Text("\(Int(gb.rounded())) GB")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(SweepitColor.muted)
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
