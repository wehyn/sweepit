import SweepitCore
import SwiftUI

private let shortListCount = 5

/// Apps by memory, each with a way to quit it, or by CPU use.
struct AppUsageList: View {
    private enum Order: String, CaseIterable {
        case memory = "Memory"
        case cpu = "CPU"
    }

    let usage: AppUsageState
    @State private var order = Order.memory
    @State private var isExpanded = false

    var body: some View {
        SectionCaption(text: "Apps") {
            Picker("Sort apps by", selection: $order) {
                ForEach(Order.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        }
        RowGroup {
            if let latest = usage.latest {
                // The leaving and the arriving list overlap while they slide, each on its own side of the switch.
                ZStack(alignment: .top) {
                    switch order {
                    case .memory: VStack(spacing: 0) { memoryRows(latest) }.transition(slide(from: -1))
                    case .cpu: VStack(spacing: 0) { cpuRows(latest) }.transition(slide(from: 1))
                    }
                }
            } else {
                AppListPlaceholder()
            }
        }
        .onHover { usage.isPointerOverList = $0 }
        .smoothly(isExpanded)
        .smoothly(order)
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

    private func slide(from side: CGFloat) -> AnyTransition {
        .offset(x: 28 * side).combined(with: .opacity)
    }

    @ViewBuilder
    private func memoryRows(_ latest: AppUsageSnapshot) -> some View {
        let apps = usage.byMemory.apps
        ForEach(isExpanded ? apps : Array(apps.prefix(shortListCount))) { app in
            AppMemoryRow(app: app, quitter: usage.quitter)
            RowDivider()
        }
        OtherProcessesRow {
            LiveNumber(text: ByteFormatting.memory(from: latest.otherMemoryBytes))
        }
        showAllButton(count: apps.count)
    }

    @ViewBuilder
    private func cpuRows(_ latest: AppUsageSnapshot) -> some View {
        let apps = usage.byCPU.apps
        let shown = isExpanded ? apps : Array(apps.prefix(shortListCount))
        let highest = max(latest.otherCPUPercent, shown.map(\.cpuPercent).max() ?? 0)
        Group {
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
        }
        .help("100% is one core working flat out, so busy apps can go above it")
        showAllButton(count: apps.count)
    }

    @ViewBuilder
    private func showAllButton(count: Int) -> some View {
        if count > shortListCount {
            RowDivider(leading: SweepitTokens.cardPadding)
            Button { isExpanded.toggle() } label: {
                Text(isExpanded ? "Show fewer" : "Show all \(count) apps")
                    .font(.body)
                    .foregroundStyle(SweepitColor.accentText)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
        }
    }
}

private struct AppMemoryRow: View {
    let app: AppResourceUsage
    let quitter: AppQuitter
    @State private var isHovered = false
    @State private var quitWidth: CGFloat = 0

    var body: some View {
        let phase = quitter.phase(for: app)
        let isClosed = app.isClosed || phase == .closed
        let offersQuit = app.canQuit && !isClosed && (phase == nil || phase == .failed)
        let showsQuit = offersQuit && isHovered
        // The size keeps this much room beside it and only slides over, so pointing at a row lays nothing out again.
        let quitRoom = offersQuit ? quitWidth + SweepitTokens.iconGap : 0
        HStack(spacing: 0) {
            PanelRow(title: app.name, subtitle: status(phase)) {
                AppUsageIcon(bundlePath: app.bundlePath)
            } trailing: {
                if !isClosed {
                    LiveNumber(text: ByteFormatting.memory(from: app.memoryBytes))
                        .padding(.leading, quitRoom)
                        .offset(x: showsQuit ? -quitRoom : 0)
                }
            }
            .accessibilityElement(children: .combine)

            // Progress and Force quit always show.
            if app.canQuit, !isClosed, !offersQuit {
                action(phase)
                    .fixedSize()
                    .padding(.trailing, SweepitTokens.cardPadding)
            }
        }
        // A plain Quit waits for the pointer, but VoiceOver and the keyboard can always reach it.
        .overlay(alignment: .trailing) {
            if offersQuit {
                action(phase)
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { quitWidth = $0 }
                    .opacity(showsQuit ? 1 : 0)
                    .offset(x: showsQuit ? 0 : 8)
                    .allowsHitTesting(showsQuit)
                    .padding(.trailing, SweepitTokens.cardPadding)
            }
        }
        .contentShape(Rectangle())
        .rowHover()
        .onHover { isHovered = $0 }
        .contextMenu {
            if offersQuit { Button("Quit \(app.name)") { quitter.quit(app) } }
        }
        .smoothly(isHovered, PanelMotion.reveal)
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
        LiveNumber(text: String(format: percent >= 100 ? "%.0f%%" : "%.1f%%", percent))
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
