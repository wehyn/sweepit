import AppKit
import SweepitCore
import SwiftUI

/// Live view of what the Mac is doing: processor, memory, power, transfers and the busiest apps.
struct MacStatusPageView: View {
    @Bindable var model: AppModel

    var body: some View {
        PanelPageScaffold(title: "Mac status", subtitle: model.isLiveSnapshotStale ? "Updating…" : "Right now") {
            if let snapshot = model.liveSnapshot {
                // Old readings stay in place, dimmed, until the first new one a moment later.
                Group {
                    cpuCard(snapshot.cpu)
                    memoryCard(snapshot.memory)
                    systemCard(snapshot)
                    busiestApps(snapshot.topProcesses)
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
            HStack(spacing: 12) {
                header(
                    title: "Memory",
                    subtitle: "\(ByteFormatting.memory(from: memory.usedBytes)) of \(ByteFormatting.memoryCapacity(from: memory.totalBytes)) used"
                )
                StatusLabel(text: "\(memory.pressure.displayTitle) pressure", color: pressureTint(for: memory.pressure))
            }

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
                memoryLegend("Free", bytes: memory.freeBytes, color: SweepitColor.kept)
                if memory.swapUsedBytes > 0 {
                    // Two GB of swap is where a Mac usually starts to feel short of memory.
                    memoryLegend("Swap", bytes: memory.swapUsedBytes, isWarning: memory.swapUsedBytes >= 2_147_483_648)
                        .help("Memory moved to the disk to make room")
                }
            }
        }
        .sweepitCard()
    }

    private func memoryLegend(_ label: String, bytes: Int64, color: Color? = nil, isWarning: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                if let color {
                    Circle().fill(color).frame(width: 6, height: 6)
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

    private func systemCard(_ snapshot: SystemMetricsSnapshot) -> some View {
        RowGroup {
            if let battery = snapshot.battery {
                batteryRow(battery)
                RowDivider(leading: SweepitTokens.cardPadding)
            }
            PanelRow(title: "Temperature", subtitle: thermalDescription(for: snapshot.thermal)) {
                EmptyView()
            } trailing: {
                StatusLabel(text: snapshot.thermal.displayTitle, color: thermalTint(for: snapshot.thermal))
            }
            RowDivider(leading: SweepitTokens.cardPadding)
            PanelRow(
                title: "Network",
                subtitle: "Down \(rate(snapshot.network.downloadBytesPerSec)), up \(rate(snapshot.network.uploadBytesPerSec))"
            ) {
                EmptyView()
            } trailing: {
                EmptyView()
            }
            RowDivider(leading: SweepitTokens.cardPadding)
            PanelRow(
                title: "Disk activity",
                subtitle: "Reading \(rate(snapshot.diskIO.readBytesPerSec)), writing \(rate(snapshot.diskIO.writeBytesPerSec))"
            ) {
                EmptyView()
            } trailing: {
                EmptyView()
            }
        }
        .monospacedDigit()
    }

    private func batteryRow(_ battery: BatteryMetrics) -> some View {
        VStack(spacing: 8) {
            header(title: "Battery", subtitle: batteryDescription(for: battery), value: "\(battery.chargePercent)%")
            LevelBar(fraction: Double(battery.chargePercent) / 100, color: batteryTint(for: battery))
        }
        .padding(.horizontal, SweepitTokens.cardPadding)
        .padding(.vertical, 11)
    }

    // MARK: - Busiest apps

    @ViewBuilder
    private func busiestApps(_ processes: [ProcessSample]) -> some View {
        SectionCaption(text: "Busiest apps") {
            Text("CPU")
                .font(.callout)
                .foregroundStyle(SweepitColor.muted)
                .padding(.trailing, SweepitTokens.cardPadding - SweepitTokens.headingInset)
                .help("100% is one core working flat out, so busy apps can go above it")
        }
        RowGroup {
            if processes.isEmpty {
                Text("No busy apps right now.")
                    .font(.callout)
                    .foregroundStyle(SweepitColor.muted)
                    .frame(maxWidth: .infinity, minHeight: SweepitTokens.rowMinHeight)
            } else {
                let shown = processes.prefix(5)
                ForEach(shown) { process in
                    if process.id != shown.first?.id { RowDivider() }
                    processRow(process)
                }
            }
        }
    }

    private func processRow(_ process: ProcessSample) -> some View {
        PanelRow(title: process.name, subtitle: "\(ByteFormatting.memory(from: process.memoryBytes)) of memory") {
            processIcon(executablePath: process.executablePath)
        } trailing: {
            LevelBar(fraction: process.normalizedBarFraction, color: processTint(for: process.cpuPercent))
                .frame(width: 64)
            RowValue(text: String(format: process.cpuPercent >= 100 ? "%.0f%%" : "%.1f%%", process.cpuPercent))
                .frame(width: 46, alignment: .trailing)
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func processIcon(executablePath: String?) -> some View {
        if let icon = ScanIconProvider.processIcon(executablePath: executablePath) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
        } else {
            TileIcon(systemImage: "gearshape.fill", color: SweepitColor.manual)
        }
    }

    // MARK: - Shared parts

    private func header(title: String, subtitle: String, value: String? = nil, valueColor: Color = .primary) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(SweepitColor.muted)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let value {
                RowValue(text: value).foregroundStyle(valueColor)
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }

    private func rate(_ bytesPerSecond: Double) -> String { ByteFormatting.rate(bytesPerSecond: bytesPerSecond) }

    // MARK: - Levels

    private func cpuTint(for percent: Double) -> Color {
        if percent >= 90 { return SweepitColor.critical }
        return percent >= 75 ? SweepitColor.review : SweepitColor.live
    }

    private func cpuTextColor(for percent: Double) -> Color {
        if percent >= 90 { return SweepitColor.critical }
        return percent >= 75 ? SweepitColor.warningText : .primary
    }

    /// Process load is per core, so it only counts as high once it fills a whole one.
    private func processTint(for percent: Double) -> Color {
        if percent >= 200 { return SweepitColor.critical }
        return percent >= 100 ? SweepitColor.review : SweepitColor.live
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
        case .serious: "Hot, so your Mac may slow down"
        case .critical: "Too hot, your Mac needs to cool down"
        }
    }

    private func batteryTint(for battery: BatteryMetrics) -> Color {
        if battery.isCharging { return SweepitColor.live }
        if battery.chargePercent <= 10 { return SweepitColor.critical }
        return battery.chargePercent <= 20 ? SweepitColor.review : SweepitColor.live
    }

    private func batteryDescription(for battery: BatteryMetrics) -> String {
        var parts = [battery.isCharging ? "Charging" : battery.isPluggedIn ? "Plugged in" : "On battery power"]
        if let minutes = battery.timeRemainingMinutes {
            parts.append(duration(minutes: minutes) + (battery.isCharging ? " until full" : " left"))
        }
        if let watts = battery.powerWatts {
            parts.append(String(format: "%.1f W", watts))
        }
        return parts.joined(separator: " · ")
    }

    private func duration(minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}

/// Coloured dot with plain text, so the level never depends on colour alone.
private struct StatusLabel: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
                .font(.callout.weight(.medium))
                .lineLimit(1)
        }
        .fixedSize()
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
