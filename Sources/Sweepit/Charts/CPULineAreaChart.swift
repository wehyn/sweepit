import SwiftUI

/// Smooth live line chart with a flat fill below it and dashed reference gridlines.
struct CPULineAreaChart: View {
    let samples: [Double]
    let maxCapacity: Int
    let tint: Color

    /// Room on the right for the scale labels and the endpoint dot.
    private static let scaleWidth: CGFloat = 38

    var body: some View {
        ZStack(alignment: .trailing) {
            Canvas { context, size in
                guard size.width > 4, size.height > 4 else { return }

                let topInset: CGFloat = 4
                let bottomInset: CGFloat = 2
                let plotHeight = max(1, size.height - topInset - bottomInset)

                // Subtle dashed reference lines at 25%, 50%, and 75%.
                for fraction in [0.25, 0.50, 0.75] {
                    let y = topInset + plotHeight * (1 - CGFloat(fraction))
                    var gridPath = Path()
                    gridPath.move(to: CGPoint(x: 0, y: y))
                    gridPath.addLine(to: CGPoint(x: size.width - Self.scaleWidth, y: y))
                    context.stroke(
                        gridPath,
                        with: .color(Color.primary.opacity(0.14)),
                        style: StrokeStyle(lineWidth: 0.75, dash: [3, 3])
                    )
                }

                guard !samples.isEmpty else { return }

                let clamped = samples.map { min(100.0, max(0.0, $0.isFinite ? $0 : 0.0)) }
                let points = buildPoints(
                    values: clamped,
                    width: size.width,
                    topInset: topInset,
                    plotHeight: plotHeight
                )

                guard let first = points.first, let last = points.last else { return }

                let linePath = smoothLinePath(through: points)

                // Filled area beneath the curve.
                var areaPath = linePath
                areaPath.addLine(to: CGPoint(x: last.x, y: size.height))
                areaPath.addLine(to: CGPoint(x: first.x, y: size.height))
                areaPath.closeSubpath()

                context.fill(areaPath, with: .color(tint.opacity(0.16)))

                // Crisp stroked telemetry line.
                context.stroke(
                    linePath,
                    with: .color(tint),
                    style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
                )

                // Live endpoint dot.
                let dotRect = CGRect(x: last.x - 2.6, y: last.y - 2.6, width: 5.2, height: 5.2)
                context.fill(Path(ellipseIn: dotRect), with: .color(tint))
            }

            VStack(alignment: .trailing) {
                Text("100%")
                Spacer()
                Text("50%")
                Spacer()
                Text("0%")
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(SweepitColor.muted)
            .allowsHitTesting(false)
        }
    }

    private func buildPoints(
        values: [Double],
        width: CGFloat,
        topInset: CGFloat,
        plotHeight: CGFloat
    ) -> [CGPoint] {
        let usableWidth = max(1, width - Self.scaleWidth)
        if values.count == 1 {
            let y = yPosition(for: values[0], topInset: topInset, plotHeight: plotHeight)
            return [CGPoint(x: 0, y: y), CGPoint(x: usableWidth, y: y)]
        }

        // Grow smoothly from a 16-slot baseline up to maxCapacity so early samples look balanced
        // and stream naturally leftward once filled.
        let slotCount = max(min(maxCapacity, 16), min(maxCapacity, values.count))
        let stepX = usableWidth / CGFloat(max(1, slotCount - 1))
        let startIndex = max(0, slotCount - values.count)

        return values.enumerated().map { offset, value in
            let x = CGFloat(startIndex + offset) * stepX
            let y = yPosition(for: value, topInset: topInset, plotHeight: plotHeight)
            return CGPoint(x: min(usableWidth, x), y: y)
        }
    }

    private func yPosition(for percent: Double, topInset: CGFloat, plotHeight: CGFloat) -> CGFloat {
        let normalized = min(1, max(0, percent / 100.0))
        return topInset + plotHeight * (1 - CGFloat(normalized))
    }

    /// Generates a smooth monotone-clamped Bezier curve that never overshoots 0% or 100%.
    private func smoothLinePath(through points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)

        guard points.count > 1 else { return path }
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }

        for index in 0..<(points.count - 1) {
            let p0 = points[index]
            let p1 = points[index + 1]
            let midX = (p0.x + p1.x) / 2
            path.addCurve(
                to: p1,
                control1: CGPoint(x: midX, y: p0.y),
                control2: CGPoint(x: midX, y: p1.y)
            )
        }
        return path
    }
}
