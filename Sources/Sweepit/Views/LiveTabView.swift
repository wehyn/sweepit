import AppKit
import SweepitCore
import SwiftUI

struct LiveTabView: View {
    @Bindable var model: AppModel

    var body: some View {
        if let snapshot = model.liveSnapshot {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: SweepitTokens.stackGap) {
                    cpuCard(snapshot.cpu)
                    memoryCard(snapshot.memory)
                    compactMetricsRow(snapshot)
                    topProcessesCard(snapshot.topProcesses)
                }
            }
        } else {
            loadingCard
        }
    }

    // MARK: - Loading Placeholder

    private var loadingCard: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(SweepitColor.live)

            Text("Sampling live telemetry…")
                .font(.system(size: 13, weight: .semibold))

            Text("Reading CPU, memory pressure, network, SSD, power, and top processes.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sweepitCard(padding: 18)
    }

    // MARK: - 1. CPU Load Card

    private func cpuCard(_ cpu: CPUMetrics) -> some View {
        let tint = cpuTint(for: cpu.totalPercent)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("CPU Load")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Text("\(Int(cpu.totalPercent.rounded()))%")
                        .font(.system(size: 20, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 1.5) {
                    Text("User \(Int(cpu.userPercent.rounded()))% · Sys \(Int(cpu.systemPercent.rounded()))%")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text(
                        String(
                            format: "Load %.2f · %.2f · %.2f",
                            cpu.loadAverage1m,
                            cpu.loadAverage5m,
                            cpu.loadAverage15m
                        )
                    )
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                }
            }

            CPULineAreaChart(
                samples: model.cpuHistory,
                maxCapacity: AppModel.maxMetricsHistoryCount,
                tint: tint
            )
            .frame(height: 58)
        }
        .sweepitCard(padding: 11)
    }

    // MARK: - 2. Memory Card

    private func memoryCard(_ memory: MemoryMetrics) -> some View {
        let pressureTint = memoryPressureTint(for: memory.pressure)

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("Memory")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text("\(ByteFormatting.memory(from: memory.usedBytes)) / \(ByteFormatting.memoryCapacity(from: memory.totalBytes))")
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)

                Spacer()

                statusPill(title: memory.pressure.displayTitle, tint: pressureTint)
            }

            GeometryReader { geo in
                let totalW = geo.size.width
                let appW = totalW * memory.appFraction
                let wiredW = totalW * memory.wiredFraction
                let compW = totalW * memory.compressedFraction

                HStack(spacing: 2) {
                    if memory.appFraction > 0.005 {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(SweepitColor.live)
                            .frame(width: max(4, appW))
                    }
                    if memory.wiredFraction > 0.005 {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(SweepitColor.liveSecondary)
                            .frame(width: max(4, wiredW))
                    }
                    if memory.compressedFraction > 0.005 {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(SweepitColor.review)
                            .frame(width: max(4, compW))
                    }
                    if memory.freeFraction > 0.005 {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(SweepitColor.track)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(height: 8)

            HStack(spacing: 10) {
                memoryLegendItem(color: SweepitColor.live, label: "App", bytes: memory.appBytes)
                memoryLegendItem(color: SweepitColor.liveSecondary, label: "Wired", bytes: memory.wiredBytes)
                memoryLegendItem(color: SweepitColor.review, label: "Comp", bytes: memory.compressedBytes)

                Spacer(minLength: 4)

                if memory.swapUsedBytes > 0 {
                    Text("Swap \(ByteFormatting.memory(from: memory.swapUsedBytes))")
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(memory.swapUsedBytes >= 2_147_483_648 ? SweepitColor.review : .secondary)
                        .lineLimit(1)
                } else {
                    Text("\(ByteFormatting.memory(from: memory.freeBytes)) free")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .sweepitCard(padding: 11)
    }

    private func memoryLegendItem(color: Color, label: String, bytes: Int64) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(ByteFormatting.memory(from: bytes))
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
    }

    // MARK: - 3. Network & Disk I/O + Battery/Thermal Row

    private func compactMetricsRow(_ snapshot: SystemMetricsSnapshot) -> some View {
        HStack(alignment: .top, spacing: SweepitTokens.stackGap) {
            ioCard(network: snapshot.network, diskIO: snapshot.diskIO)
            powerAndThermalCard(
                battery: snapshot.battery,
                thermal: snapshot.thermal,
                cpu: snapshot.cpu
            )
        }
    }

    private func ioCard(network: NetworkMetrics, diskIO: DiskIOMetrics) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Network & SSD")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    rateBadge(
                        symbol: "arrow.down",
                        tint: network.downloadBytesPerSec > 1024 ? SweepitColor.live : .secondary,
                        value: ByteFormatting.rate(bytesPerSecond: network.downloadBytesPerSec)
                    )
                    Spacer(minLength: 2)
                    rateBadge(
                        symbol: "arrow.up",
                        tint: .secondary,
                        value: ByteFormatting.rate(bytesPerSecond: network.uploadBytesPerSec)
                    )
                }

                Divider()
                    .opacity(0.55)

                HStack(spacing: 6) {
                    textRateBadge(
                        prefix: "R",
                        tint: diskIO.readBytesPerSec > 1024 ? SweepitColor.live : .secondary,
                        value: ByteFormatting.rate(bytesPerSecond: diskIO.readBytesPerSec)
                    )
                    Spacer(minLength: 2)
                    textRateBadge(
                        prefix: "W",
                        tint: diskIO.writeBytesPerSec > 1024 ? SweepitColor.liveSecondary : .secondary,
                        value: ByteFormatting.rate(bytesPerSecond: diskIO.writeBytesPerSec)
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
        .sweepitCard(padding: 11)
    }

    private func rateBadge(symbol: String, tint: Color, value: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(tint)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
    }

    private func textRateBadge(prefix: String, tint: Color, value: String) -> some View {
        HStack(spacing: 3.5) {
            Text(prefix)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(tint)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
    }

    @ViewBuilder
    private func powerAndThermalCard(
        battery: BatteryMetrics?,
        thermal: ThermalLevel,
        cpu: CPUMetrics
    ) -> some View {
        let thermalTint = thermalTint(for: thermal)

        if let battery {
            let batTint = batteryTint(for: battery)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Text("Power & Thermal")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    statusPill(title: thermal.displayTitle, tint: thermalTint)
                }

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: batterySymbol(for: battery))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(batTint)
                    Text("\(battery.chargePercent)%")
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                    Text(batteryStatusText(for: battery))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    if let minutes = battery.timeRemainingMinutes {
                        Text(formattedDuration(minutes: minutes))
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let watts = battery.powerWatts {
                        if battery.timeRemainingMinutes != nil {
                            Text("·")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }
                        Text(String(format: "%.1f W", watts))
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if battery.timeRemainingMinutes == nil && battery.powerWatts == nil {
                        Text("\(cpu.activeCoreCount) cores active")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .sweepitCard(padding: 11)
        } else {
            // Desktop Mac fallback (no internal battery).
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Text("Thermal & Cores")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    statusPill(title: thermal.displayTitle, tint: thermalTint)
                }

                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(SweepitColor.live)
                    Text("\(cpu.activeCoreCount) / \(cpu.logicalCoreCount) cores")
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                }

                Text(String(format: "1m load %.2f · Idle %d%%", cpu.loadAverage1m, Int(cpu.idlePercent.rounded())))
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .sweepitCard(padding: 11)
        }
    }

    // MARK: - 4. Busiest Right Now (Top Processes)

    private func topProcessesCard(_ processes: [ProcessSample]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Busiest right now")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("CPU · RAM")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            if processes.isEmpty {
                Text("No active processes reported yet.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 6) {
                    ForEach(processes.prefix(5)) { process in
                        processRow(process)
                    }
                }
            }
        }
        .sweepitCard(padding: 11)
    }

    private func processRow(_ process: ProcessSample) -> some View {
        let barTint = processBarTint(for: process.cpuPercent)

        return HStack(spacing: 7) {
            processIconView(executablePath: process.executablePath)

            Text(process.name)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(SweepitColor.track)
                    .frame(width: 56, height: 5)

                Capsule()
                    .fill(barTint)
                    .frame(
                        width: process.cpuPercent > 0.2
                            ? max(3, 56 * process.normalizedBarFraction)
                            : 0,
                        height: 5
                    )
            }
            .frame(width: 56, height: 5, alignment: .leading)

            Text(formattedCPU(process.cpuPercent))
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(process.cpuPercent >= 100 ? barTint : .primary)
                .frame(width: 44, alignment: .trailing)
                .lineLimit(1)

            Text(ByteFormatting.memory(from: process.memoryBytes))
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func processIconView(executablePath: String?) -> some View {
        if let icon = ScanIconProvider.processIcon(executablePath: executablePath) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)
        } else {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
        }
    }

    // MARK: - Semantic Tints & Formatting Helpers

    private func statusPill(title: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(tint)
                .frame(width: 5.5, height: 5.5)
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2)
        .background(
            Capsule()
                .fill(tint.opacity(0.13))
        )
    }

    private func cpuTint(for percent: Double) -> Color {
        if percent >= 90 {
            SweepitColor.critical
        } else if percent >= 75 {
            SweepitColor.review
        } else {
            SweepitColor.live
        }
    }

    private func memoryPressureTint(for pressure: MemoryPressureLevel) -> Color {
        switch pressure {
        case .nominal: SweepitColor.live
        case .warning: SweepitColor.review
        case .critical: SweepitColor.critical
        }
    }

    private func thermalTint(for thermal: ThermalLevel) -> Color {
        switch thermal {
        case .nominal: SweepitColor.live
        case .fair: SweepitColor.review
        case .serious, .critical: SweepitColor.critical
        }
    }

    private func batteryTint(for battery: BatteryMetrics) -> Color {
        if battery.isCharging {
            return SweepitColor.live
        }
        if battery.chargePercent <= 10 {
            return SweepitColor.critical
        }
        if battery.chargePercent <= 20 {
            return SweepitColor.review
        }
        return SweepitColor.live
    }

    private func batterySymbol(for battery: BatteryMetrics) -> String {
        if battery.isCharging {
            return "battery.100percent.bolt"
        }
        switch battery.chargePercent {
        case 88...100: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private func batteryStatusText(for battery: BatteryMetrics) -> String {
        if battery.isCharging {
            return "Charging"
        }
        if battery.isPluggedIn {
            return "Plugged in"
        }
        return "On battery"
    }

    private func processBarTint(for cpuPercent: Double) -> Color {
        if cpuPercent >= 200 {
            SweepitColor.critical
        } else if cpuPercent >= 100 {
            SweepitColor.review
        } else {
            SweepitColor.live
        }
    }

    private func formattedCPU(_ percent: Double) -> String {
        if percent >= 100 {
            return String(format: "%.0f%%", percent)
        }
        return String(format: "%.1f%%", percent)
    }

    private func formattedDuration(minutes: Int) -> String {
        let hours = minutes / 60
        let mins = minutes % 60
        if hours > 0 {
            return "\(hours)h \(mins)m"
        }
        return "\(mins)m"
    }
}
