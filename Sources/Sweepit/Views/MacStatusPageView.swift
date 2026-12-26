import AppKit
import SweepitCore
import SwiftUI

/// Live view of what the Mac is doing. The state of the whole Mac comes first and fits without scrolling;
/// the apps behind it follow.
struct MacStatusPageView: View {
    @Bindable var model: AppModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        PanelPageScaffold(title: "Mac status", subtitle: model.isLiveSnapshotStale ? "Updating…" : "Right now") {
            if let snapshot = model.liveSnapshot {
                // Old readings stay in place, dimmed, until the first new one a moment later.
                Group {
                    cpuCard(snapshot.cpu)
                    memoryCard(snapshot.memory)
                    systemTiles(snapshot)
                    AppUsageList(usage: model.appUsage)
                }
                .opacity(model.isLiveSnapshotStale ? 0.5 : 1)
            } else {
                PanelMessage(
                    title: "Checking your Mac…",
                    message: "Reading CPU, memory, network, disk, power and the busiest apps."
                )
                .sweepitCard(padding: 0)
            }
        }
    }

    // MARK: - CPU

    private func cpuCard(_ cpu: CPUMetrics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header(
                title: "CPU",
                subtitle: "User \(percent(cpu.userPercent)), system \(percent(cpu.systemPercent)), idle \(percent(cpu.idlePercent))",
                value: percent(cpu.totalPercent),
                valueColor: cpuTextColor(for: cpu.totalPercent)
            )

            CPULineAreaChart(
                samples: model.cpuHistory,
                maxCapacity: AppModel.maxMetricsHistoryCount,
                tint: cpuTint(for: cpu.totalPercent)
            )
            .frame(height: 72)
            .accessibilityHidden(true)

            HStack {
                Text("\(cpu.activeCoreCount) of \(cpu.logicalCoreCount) cores active")
                Spacer(minLength: 8)
                Text(String(format: "Load %.2f · %.2f · %.2f", cpu.loadAverage1m, cpu.loadAverage5m, cpu.loadAverage15m))
                    .help("Average load over the last 1, 5 and 15 minutes")
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(SweepitColor.muted)
            .lineLimit(1)
        }
        .sweepitCard()
    }

    // MARK: - Memory

    private func memoryCard(_ memory: MemoryMetrics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header(
                title: "Memory",
                subtitle: "\(memory.pressure.displayTitle) pressure, \(ByteFormatting.memoryCapacity(from: memory.totalBytes)) in total",
                dot: pressureTint(for: memory.pressure),
                value: ByteFormatting.memory(from: memory.usedBytes)
            )

            MemoryBar(segments: [
                (memory.appFraction, SweepitColor.live),
                (memory.wiredFraction, SweepitColor.liveSecondary),
                (memory.compressedFraction, SweepitColor.review),
                (memory.freeFraction, SweepitColor.track)
            ])

            HStack(alignment: .top, spacing: 6) {
                memoryLegend("App", bytes: memory.appBytes, color: SweepitColor.live)
                memoryLegend("Wired", bytes: memory.wiredBytes, color: SweepitColor.liveSecondary)
                    .help("Memory macOS needs to keep loaded")
                memoryLegend("Compressed", bytes: memory.compressedBytes, color: SweepitColor.review)
                memoryLegend("Free", bytes: memory.freeBytes, color: colorScheme == .light ? SweepitColor.track : SweepitColor.kept, edge: SweepitColor.trackEdge)
                if memory.swapUsedBytes > 0 {
                    // Two GB of swap is where a Mac usually starts to feel short of memory.
                    memoryLegend("Swap", bytes: memory.swapUsedBytes, isWarning: memory.swapUsedBytes >= 2_147_483_648)
                        .help("Memory moved to the disk to make room")
                }
            }
        }
        .sweepitCard()
    }

    private func memoryLegend(_ label: String, bytes: Int64, color: Color? = nil, edge: Color = .clear, isWarning: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if let color {
                    Circle().fill(color)
                        .overlay { Circle().strokeBorder(edge, lineWidth: 0.5) }
                        .frame(width: 6, height: 6)
                }
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(SweepitColor.muted)
                    .fixedSize()
            }
            Text(ByteFormatting.memory(from: bytes))
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(isWarning ? SweepitColor.warningText : .primary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Power, heat and transfers

    private func systemTiles(_ snapshot: SystemMetricsSnapshot) -> some View {
        Grid(horizontalSpacing: SweepitTokens.cardGap, verticalSpacing: SweepitTokens.cardGap) {
            GridRow {
                SystemTile(
                    title: "Temperature",
                    symbol: "thermometer.medium",
                    value: snapshot.chipTemperature.map(temperature) ?? snapshot.thermal.displayTitle,
                    detail: thermalDescription(for: snapshot.thermal),
                    dot: thermalTint(for: snapshot.thermal)
                )
                .help(snapshot.chipTemperature == nil ? "" : "Hottest part of the chip")
                .gridCellColumns(snapshot.battery == nil ? 2 : 1)
                if let battery = snapshot.battery {
                    SystemTile(
                        title: "Battery",
                        symbol: "battery.100percent",
                        value: "\(battery.chargePercent)%",
                        detail: batteryDescription(for: battery),
                        dot: batteryWarning(for: battery)
                    )
                    .help(batteryPower(for: battery))
                }
            }
            GridRow {
                SystemTile(
                    title: "Network",
                    symbol: "network",
                    value: "\(rate(snapshot.network.downloadBytesPerSec)) down",
                    detail: "\(rate(snapshot.network.uploadBytesPerSec)) up"
                )
                SystemTile(
                    title: "Disk",
                    symbol: "internaldrive",
                    value: "\(rate(snapshot.diskIO.readBytesPerSec)) read",
                    detail: "\(rate(snapshot.diskIO.writeBytesPerSec)) written"
                )
            }
        }
    }

    // MARK: - Shared parts

    private func header(title: String, subtitle: String, dot: Color? = nil, value: String, valueColor: Color = .primary) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                HStack(spacing: 6) {
                    if let dot { StatusDot(color: dot) }
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(SweepitColor.muted)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(value)
                .font(.title.weight(.semibold))
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .fixedSize()
                .rollingNumber(value)
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }

    private func rate(_ bytesPerSecond: Double) -> String { ByteFormatting.rate(bytesPerSecond: bytesPerSecond) }

    /// In Celsius or Fahrenheit, whichever the user's region settings ask for.
    private func temperature(_ celsius: Double) -> String {
        Measurement(value: celsius, unit: UnitTemperature.celsius).formatted(
            .measurement(width: .abbreviated, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0)))
        )
    }

    // MARK: - Levels

    private func cpuTint(for percent: Double) -> Color {
        if percent >= 90 { return SweepitColor.critical }
        return percent >= 75 ? SweepitColor.review : SweepitColor.live
    }

    private func cpuTextColor(for percent: Double) -> Color {
        if percent >= 90 { return SweepitColor.criticalText }
        return percent >= 75 ? SweepitColor.warningText : .primary
    }

    private func pressureTint(for pressure: MemoryPressureLevel) -> Color {
        switch pressure {
        case .nominal: SweepitColor.safe
        case .warning: SweepitColor.review
        case .critical: SweepitColor.critical
        }
    }

    private func thermalTint(for thermal: ThermalLevel) -> Color {
        switch thermal {
        case .nominal: SweepitColor.safe
        case .fair: SweepitColor.review
        case .serious, .critical: SweepitColor.critical
        }
    }

    private func thermalDescription(for thermal: ThermalLevel) -> String {
        switch thermal {
        case .nominal: "Within normal limits"
        case .fair: "Slightly warm"
        case .serious: "Your Mac may slow down"
        case .critical: "Your Mac must cool down"
        }
    }

    /// Only a low battery needs a colour.
    private func batteryWarning(for battery: BatteryMetrics) -> Color? {
        guard !battery.isCharging, battery.chargePercent <= 20 else { return nil }
        return battery.chargePercent <= 10 ? SweepitColor.critical : SweepitColor.review
    }

    private func batteryDescription(for battery: BatteryMetrics) -> String {
        let time = battery.timeRemainingMinutes.map(duration)
        return switch battery.powerSource {
        case .adapter: "Using power adapter"
        case .adapterCharging: time.map { "Adapter, full in \($0)" } ?? "Charging from adapter"
        case .adapterAndBattery: "Adapter and battery"
        case .battery: time.map { "\($0) left" } ?? "Using battery"
        }
    }

    private func batteryPower(for battery: BatteryMetrics) -> String {
        [
            battery.powerWatts.map { String(format: "Battery %.1f W", $0) },
            battery.adapterWatts.map { "Adapter up to \($0) W" }
        ].compactMap { $0 }.joined(separator: ", ")
    }

    private func duration(minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}

/// Always beside text, so the level never depends on colour alone.
private struct StatusDot: View {
    let color: Color

    var body: some View {
        Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
    }
}

/// One reading: what it is, the value, and a line of context.
private struct SystemTile: View {
    let title: String
    let symbol: String
    let value: String
    let detail: String
    var dot: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(title)
            }
            .font(.subheadline)
            .foregroundStyle(SweepitColor.muted)
            .padding(.bottom, 4)
            HStack(spacing: 6) {
                if let dot { StatusDot(color: dot) }
                Text(value)
                    .font(.title3.weight(.semibold))
                    .rollingNumber(value)
            }
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(SweepitColor.muted)
        }
        .monospacedDigit()
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, SweepitTokens.cardPadding)
        .padding(.vertical, 12)
        .sweepitCard(padding: 0)
        .accessibilityElement(children: .combine)
    }
}

/// How physical memory is divided, as flat segments. Slivers too thin to see are left out.
private struct MemoryBar: View {
    let segments: [(fraction: Double, color: Color)]

    var body: some View {
        GeometryReader { geo in
            let visible = segments.filter { $0.fraction > 0.005 }
            let gap: CGFloat = 2
            let width = max(0, geo.size.width - CGFloat(max(0, visible.count - 1)) * gap)
            let total = max(0.0001, visible.reduce(0) { $0 + $1.fraction })
            HStack(spacing: gap) {
                ForEach(Array(visible.enumerated()), id: \.offset) { _, segment in
                    Rectangle()
                        .fill(segment.color)
                        .frame(width: width * CGFloat(segment.fraction / total))
                }
            }
        }
        .frame(height: 8)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}
