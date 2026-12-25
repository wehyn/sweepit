import SweepitCore
import SwiftUI

private let shortListCount = 5

/// Apps by memory, each with a way to quit it.
struct AppMemoryList: View {
    let usage: AppUsageState
    @State private var isExpanded = false

    var body: some View {
        let apps = usage.byMemory.apps
        SectionCaption(text: "Apps by memory") {
            // Keeps its place when hidden, so the rows below don't move when it appears.
            let isNeeded = apps.count > shortListCount
            Button(isExpanded ? "Show fewer" : "Show all \(apps.count)") { isExpanded.toggle() }
                .panelButton(.row)
                .accessibilityLabel(isExpanded ? "Show fewer apps" : "Show all \(apps.count) apps")
                .opacity(isNeeded ? 1 : 0)
                .disabled(!isNeeded)
                .accessibilityHidden(!isNeeded)
        }
        RowGroup {
            if let latest = usage.latest {
                ForEach(isExpanded ? apps : Array(apps.prefix(shortListCount))) { app in
                    AppMemoryRow(app: app, quitter: usage.quitter)
                    RowDivider()
                }
                OtherProcessesRow {
                    RowValue(text: ByteFormatting.memory(from: latest.otherMemoryBytes))
                }
            } else {
                AppListPlaceholder()
            }
        }
        .onHover { usage.isPointerOverList = $0 }
        .smoothly(isExpanded)
        .confirmationDialog(
            "Force quit \(usage.quitter.pendingForceQuit?.name ?? "this app")?",
            isPresented: Binding(
                get: { usage.quitter.pendingForceQuit != nil },
                set: { if !$0 { usage.quitter.cancelForceQuit() } }
            ),
            presenting: usage.quitter.pendingForceQuit
        ) { app in
            Button("Force Quit", role: .destructive) { usage.quitter.confirmForceQuit(app) }
        } message: { app in
            Text("Unsaved changes in \(app.name) will be lost.")
        }
    }
}

/// Apps by CPU use.
struct BusiestAppsList: View {
    let usage: AppUsageState

    var body: some View {
        SectionCaption(text: "Busiest apps") {
            Text("CPU")
                .font(.callout)
                .foregroundStyle(SweepitColor.muted)
                .padding(.trailing, SweepitTokens.cardPadding - SweepitTokens.headingInset)
                .help("100% is one core working flat out, so busy apps can go above it")
        }
        RowGroup {
            if let latest = usage.latest {
                let shown = usage.byCPU.apps.prefix(shortListCount)
                let highest = max(latest.otherCPUPercent, shown.map(\.cpuPercent).max() ?? 0)
                ForEach(shown) { app in
                    PanelRow(title: app.name, subtitle: "\(ByteFormatting.memory(from: app.memoryBytes)) of memory") {
                        AppUsageIcon(bundlePath: app.bundlePath)
                    } trailing: {
                        CPULevel(percent: app.cpuPercent, highest: highest)
                    }
                    .monospacedDigit()
                    .accessibilityElement(children: .combine)
                    RowDivider()
                }
                OtherProcessesRow {
                    CPULevel(percent: latest.otherCPUPercent, highest: highest)
                }
            } else {
                AppListPlaceholder()
            }
        }
    }
}

private struct AppMemoryRow: View {
    let app: AppResourceUsage
    let quitter: AppQuitter

    var body: some View {
        let phase = quitter.phase(for: app)
        let isClosed = app.isClosed || phase == .closed
        HStack(spacing: 0) {
            PanelRow(title: app.name, subtitle: status(phase)) {
                AppUsageIcon(bundlePath: app.bundlePath)
            } trailing: {
                if !isClosed {
                    RowValue(text: ByteFormatting.memory(from: app.memoryBytes))
                }
            }
            .accessibilityElement(children: .combine)

            if app.canQuit, !isClosed {
                action(phase)
                    .fixedSize()
                    .padding(.trailing, SweepitTokens.cardPadding)
            }
        }
        .smoothly(phase)
        .onChange(of: phase) { _, phase in
            guard phase != nil, let status = status(phase) else { return }
            AccessibilityNotification.Announcement("\(app.name): \(status)").post()
        }
    }

    @ViewBuilder
    private func action(_ phase: AppQuitter.Phase?) -> some View {
        switch phase {
        case .quitting, .forceQuitting:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(phase == .forceQuitting ? "Force quitting \(app.name)" : "Quitting \(app.name)")
        case .stillOpen:
            Button("Force quit…") { quitter.requestForceQuit(app) }
                .panelButton(.row)
                .accessibilityLabel("Force quit \(app.name)…")
        case .failed, .closed, nil:
            Button("Quit") { quitter.quit(app) }
                .panelButton(.row)
                .help("Quit \(app.name)")
                .accessibilityLabel("Quit \(app.name)")
        }
    }

    private func status(_ phase: AppQuitter.Phase?) -> String? {
        if app.isClosed { return "Closed" }
        return switch phase {
        case .quitting: "Quitting…"
        case .forceQuitting: "Force quitting…"
        case .stillOpen: "Still open, may need an answer"
        case .failed: "Couldn't be quit"
        case .closed: "Closed"
        case nil: nil
        }
    }
}

/// Total for what isn't an app. It has no Quit button, because parts of macOS are in it.
private struct OtherProcessesRow<Trailing: View>: View {
    @ViewBuilder let trailing: Trailing

    var body: some View {
        PanelRow(title: "Other processes", subtitle: "Tools and parts of macOS") {
            TileIcon(systemImage: "gearshape.fill", color: SweepitColor.manual)
        } trailing: {
            trailing
        }
        .help("Everything that isn't an app, including web pages open in Safari. Some parts of macOS can't be read and are left out.")
        .accessibilityElement(children: .combine)
    }
}

private struct CPULevel: View {
    let percent: Double
    let highest: Double

    var body: some View {
        LevelBar(fraction: MetricsMath.normalizedBarFraction(cpuPercent: percent, maxProcessCPU: highest), color: tint)
            .frame(width: 64)
        RowValue(text: String(format: percent >= 100 ? "%.0f%%" : "%.1f%%", percent))
            .frame(width: 46, alignment: .trailing)
    }

    /// Load is per core, so it only counts as high once it fills a whole one.
    private var tint: Color {
        if percent >= 200 { return SweepitColor.critical }
        return percent >= 100 ? SweepitColor.review : SweepitColor.live
    }
}

private struct AppUsageIcon: View {
    let bundlePath: String

    var body: some View {
        Image(nsImage: ScanIconProvider.fileIcon(forPath: bundlePath))
            .resizable()
            .interpolation(.high)
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
    }
}

private struct AppListPlaceholder: View {
    var body: some View {
        Text("Checking your apps…")
            .font(.callout)
            .foregroundStyle(SweepitColor.muted)
            .frame(maxWidth: .infinity, minHeight: SweepitTokens.rowMinHeight)
    }
}
