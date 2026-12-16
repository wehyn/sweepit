import SwiftUI

/// Smooth live area + line telemetry chart with dashed reference gridlines and a soft vertical gradient fill.
struct CPULineAreaChart: View {
    let samples: [Double]
    let maxCapacity: Int
    let tint: Color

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
                    gridPath.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(
                        gridPath,
                        with: .color(Color.primary.opacity(0.085)),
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

                let gradient = Gradient(stops: [
                    .init(color: tint.opacity(0.28), location: 0.0),
                    .init(color: tint.opacity(0.09), location: 0.65),
                    .init(color: tint.opacity(0.01), location: 1.0)
                ])
                context.fill(
                    areaPath,
                    with: .linearGradient(
                        gradient,
                        startPoint: CGPoint(x: 0, y: topInset),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )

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

            VStack {
                Text("100%")
                Spacer()
                Text("50%")
                Spacer()
                Text("0%")
            }
            .font(.system(size: 8.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.tertiary)
            .padding(.trailing, 2)
            .allowsHitTesting(false)
        }
    }

    private func buildPoints(
        values: [Double],
        width: CGFloat,
        topInset: CGFloat,
        plotHeight: CGFloat
    ) -> [CGPoint] {
        let usableWidth = max(1, width - 26) // Reserve subtle room on right for scale ticks & dot.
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
