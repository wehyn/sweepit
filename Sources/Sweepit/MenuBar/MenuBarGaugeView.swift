import SwiftUI

/// Live ring gauge + tabular readout rendered inside the macOS menu bar item.
struct MenuBarGaugeView: View {
    let fillFraction: Double
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            Image(nsImage: ringImage(fraction: fillFraction))
                .renderingMode(.template)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
        }
    }

    /// Renders a crisp template ring image so macOS automatically tints it for light/dark menu bars.
    private func ringImage(fraction: Double) -> NSImage {
        let size = NSSize(width: 15, height: 15)
        let clamped = min(1, max(0, fraction))
        let image = NSImage(size: size, flipped: false) { rect in
            let lineWidth: CGFloat = 2.1
            let inset = lineWidth / 2 + 1
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let radius = (min(rect.width, rect.height) / 2) - inset

            let trackPath = NSBezierPath()
            trackPath.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            trackPath.lineWidth = lineWidth
            NSColor.labelColor.withAlphaComponent(0.32).setStroke()
            trackPath.stroke()

            if clamped > 0.005 {
                let startAngle: CGFloat = 90
                let endAngle: CGFloat = 90 - CGFloat(clamped * 360)
                let arcPath = NSBezierPath()
                arcPath.appendArc(
                    withCenter: center,
                    radius: radius,
                    startAngle: startAngle,
                    endAngle: endAngle,
                    clockwise: true
                )
                arcPath.lineWidth = lineWidth
                arcPath.lineCapStyle = .round
                NSColor.labelColor.setStroke()
                arcPath.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
