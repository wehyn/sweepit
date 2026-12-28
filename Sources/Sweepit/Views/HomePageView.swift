import SweepitCore
import SwiftUI

/// First page of the panel: free space, what can be cleaned and the way to every other page.
struct HomePageView: View {
    @Bindable var model: AppModel

    private var hasItems: Bool { !model.scanSnapshot.items.isEmpty }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: SweepitTokens.stackGap) {
                StorageHeroView(model: model)

                if let summary = model.lastCleanSummary {
                    CleanResultNotice(
                        summary: summary,
                        onViewLog: { model.openOperationLog() },
                        onDismiss: { model.dismissCleanSummary() }
                    )
                    .transition(.card)
                }

                if model.shouldShowFDABanner {
                    FDAOnboardingBanner(
                        isBundledApp: model.isBundledApp,
                        onOpenSettings: { model.openFullDiskAccessSettings() },
                        onRevealApp: { model.revealAppBundleInFinder() },
                        onRecheck: { model.recheckFullDiskAccess() },
                        onDismiss: { model.dismissedFDABanner = true }
                    )
                    .transition(.card)
                }

                if hasItems {
                    reclaimableCaption
                    tierRows
                    // The access banner already says so.
                    if let unfinishedText, !model.shouldShowFDABanner {
                        Text(unfinishedText)
                            .font(.subheadline)
                            .foregroundStyle(SweepitColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, SweepitTokens.headingInset)
                            // A footer of the rows above.
                            .padding(.top, SweepitTokens.relatedGap - SweepitTokens.stackGap)
                    }
                } else {
                    emptyOrScanningCard
                }

                tiles
            }
            .trueColors()
            .smoothly([hasItems, model.lastCleanSummary != nil, model.shouldShowFDABanner])
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SweepitTokens.outerPadding)
            .padding(.top, 2)
            .padding(.bottom, SweepitTokens.outerPadding)
        }
    }

    // MARK: - Tiers

    private var reclaimableCaption: some View {
        SectionCaption(text: reclaimableText) {
            if let preset = model.offeredPreset {
                Button(preset == .addReview ? "Add Review" : "Safe only") {
                    model.applyPreset(preset)
                }
                .panelButton(.row)
                .disabled(model.isCleaning)
                .help(presetHelp(preset))
            }
        }
    }

    private func presetHelp(_ preset: SelectionPreset) -> String {
        guard preset == .addReview else { return "Select everything in Safe and nothing in Review" }
        return model.scanSnapshot.items.contains(where: \.isTrash)
            ? "Select everything in Safe and Review except the Trash"
            : "Select everything in Safe and Review"
    }

    private var reclaimableText: String {
        guard model.totalReclaimableBytes > 0 else {
            return model.isScanning ? "Nothing found yet" : "Nothing to clean right now"
        }
        let selected = model.selectionTotals
        guard selected.itemCount > 0 else { return "Nothing selected" }
        return "\(ByteFormatting.string(from: selected.bytes)) to clean in \(selected.itemCount) \(selected.itemCount == 1 ? "place" : "places")"
    }

    private var tierRows: some View {
        RowGroup {
            tierRow(.safe, subtitle: "Deleted now, rebuilt when needed", bytes: model.reclaimableSafeBytes)
            RowDivider()
            tierRow(
                .review,
                subtitle: reviewSubtitle,
                bytes: model.reclaimableReviewBytes
            )
            RowDivider()
            tierRow(.manual, subtitle: "Clean up inside each app or macOS", bytes: model.scanSnapshot.manualBytes)
        }
    }

    private var reviewSubtitle: String {
        let items = model.scanSnapshot.items(for: .review)
        return switch items.removalOutlook(trashReviewItems: model.trashReviewItems) {
        case .allToTrash: "Worth a look, goes to the Trash"
        case .allForGood: "Worth a look, deleted for good"
        case .mixed: "Worth a look, some deleted for good"
        }
    }

    private func tierRow(_ tier: RiskTier, subtitle: String, bytes: Int64) -> some View {
        let isEmpty = model.scanSnapshot.items(for: tier).isEmpty
        let emptyText = model.isScanning ? "Nothing found yet" : "Nothing left here"
        return Button { model.open(.tier(tier)) } label: {
            PanelRow(title: tier.shortTitle, subtitle: isEmpty ? emptyText : subtitle) {
                TileIcon(systemImage: tier.symbol, color: tier.tint)
            } trailing: {
                // Some Manual entries, such as macOS snapshots, have no known size.
                if bytes > 0 { RowValue(text: ByteFormatting.string(from: bytes)) }
                if !isEmpty { RowChevron() }
            }
        }
        .buttonStyle(RowButtonStyle())
        .disabled(isEmpty)
    }

    /// Said whenever a check could not look, so its silence is not taken for "nothing there".
    private var unfinishedText: String? {
        let count = model.scanSnapshot.unfinishedProbes
        guard count > 0, !model.isScanning else { return nil }
        let checks = count == 1 ? "1 check" : "\(count) checks"
        let advice = model.fdaStatus == .denied ? " Turn on Full Disk Access in System Settings to include it." : ""
        return "\(checks) couldn't finish, so there may be more to clean.\(advice)"
    }

    // MARK: - Empty and first scan

    private var emptyOrScanningCard: some View {
        Group {
            if model.isScanning || model.lastScannedAt == nil {
                VStack(spacing: 0) {
                    PanelMessage(
                        title: "Looking for things to clean",
                        message: "Checking caches, logs, the Trash, Xcode and package managers."
                    )
                    if model.totalProbes > 0 {
                        VStack(spacing: 6) {
                            LevelBar(fraction: Double(model.completedProbes) / Double(model.totalProbes))
                            Text("\(model.completedProbes) of \(model.totalProbes) checks done")
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(SweepitColor.muted)
                        }
                        .padding(.horizontal, 60)
                        .padding(.bottom, 24)
                    }
                }
            } else if let unfinishedText {
                PanelMessage(
                    systemImage: "exclamationmark",
                    color: SweepitColor.review,
                    title: "Couldn't check everything",
                    message: unfinishedText
                )
            } else {
                PanelMessage(
                    systemImage: "checkmark",
                    title: "Nothing to clean",
                    message: "No caches, old logs or installers over 1 MB were found."
                )
            }
        }
        .sweepitCard(padding: 0)
    }

    // MARK: - Tiles

    private var tiles: some View {
        Grid(horizontalSpacing: SweepitTokens.cardGap, verticalSpacing: SweepitTokens.cardGap) {
            GridRow {
                tile("Applications", subtitle: applicationsSubtitle, symbol: "square.grid.2x2", color: SweepitColor.applications, page: .applications)
                tile("Disk map", subtitle: "What uses space", symbol: "folder", color: SweepitColor.diskMap, page: .diskMap)
            }
            GridRow {
                tile("Activity", subtitle: activitySubtitle, symbol: "clock", color: SweepitColor.activity, page: .activity)
                tile("Mac status", subtitle: macStatusSubtitle, symbol: "waveform.path.ecg", color: SweepitColor.macStatus, page: .macStatus)
            }
        }
    }

    private func tile(_ title: String, subtitle: String, symbol: String, color: Color, page: PanelPage) -> some View {
        Button { model.open(page) } label: {
            PanelRow(title: title, subtitle: subtitle) {
                TileIcon(systemImage: symbol, color: color)
            } trailing: {
                EmptyView()
            }
        }
        .buttonStyle(RowButtonStyle())
        .sweepitCard(padding: 0)
    }

    /// The size is known only after the Applications page has been opened once.
    private var applicationsSubtitle: String {
        guard let snapshot = model.apps.snapshot, snapshot.isComplete else { return "Sizes and uninstall" }
        return ByteFormatting.string(from: snapshot.apps.reduce(0) { $0 + $1.totalBytes })
    }

    private var activitySubtitle: String {
        switch model.operationHistory.count {
        case 0: "No cleanups yet"
        case 1: "1 recent cleanup"
        case let count: "\(count) recent cleanups"
        }
    }

    /// The selected menu-bar metric is kept live while the panel is closed.
    private var macStatusSubtitle: String {
        switch model.menuBarMetric {
        case .cpuLoad:
            if let cpu = model.liveCPUPercent { return "CPU \(Int(cpu.rounded()))%" }
        case .memoryUsed:
            if let memory = model.liveMemoryMetrics {
                return "RAM \(ByteFormatting.memory(from: memory.usedBytes))"
            }
        case .memoryAndCPU:
            if let memory = model.liveMemoryMetrics, let cpu = model.liveCPUPercent {
                return "RAM \(ByteFormatting.memory(from: memory.usedBytes)) · CPU \(Int(cpu.rounded()))%"
            }
        case .freeSpace, .reclaimable:
            break
        }
        return "CPU and memory"
    }
}

/// Large free-space figure with the storage bar and its legend.
private struct StorageHeroView: View {
    let model: AppModel

    private struct Segment: Identifiable {
        let title: String
        let color: Color
        let bytes: Int64
        var id: String { title }
    }

    private var segments: [Segment] {
        let volume = model.volume
        return [
            Segment(title: "Kept", color: SweepitColor.kept, bytes: max(0, volume.usedBytes - model.totalReclaimableBytes)),
            Segment(title: "Safe", color: SweepitColor.safe, bytes: model.reclaimableSafeBytes),
            Segment(title: "Review", color: SweepitColor.review, bytes: model.reclaimableReviewBytes),
            Segment(title: "Free", color: SweepitColor.track, bytes: volume.availableBytes)
        ].filter { $0.bytes > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                freeSpace
                Spacer(minLength: 8)
                if model.lastScannedAt != nil {
                    detail(model.scanStatusText)
                }
            }
            HStack {
                detail("\(ByteFormatting.string(from: model.volume.usedBytes)) used of \(ByteFormatting.string(from: model.volume.totalBytes))")
                    .help(model.volume.name)
                Spacer(minLength: 8)
                detail("\(model.volume.usedPercent)% used")
            }
            if model.volume.totalBytes > 0 {
                bar.padding(.top, 12)
                legend.padding(.top, 12)
            }
        }
        .padding(.horizontal, SweepitTokens.headingInset)
    }

    private var freeSpace: some View {
        // Always one decimal, so the headline keeps its shape while the number changes.
        let bytes = Double(model.volume.availableBytes)
        let isTerabytes = bytes >= 1e12
        let number = (bytes / (isTerabytes ? 1e12 : 1e9)).formatted(.number.precision(.fractionLength(1)))
        let unit = isTerabytes ? "TB " : "GB "

        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(number)
                .font(.system(size: 38, weight: .bold))
                .tracking(-1)
                .monospacedDigit()
                .rollingNumber(number)
            Text("\(unit)free")
                .font(.title2.weight(.semibold))
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.body)
            .monospacedDigit()
            .foregroundStyle(SweepitColor.muted)
            .lineLimit(1)
    }

    private var bar: some View {
        GeometryReader { geo in
            let shown = segments
            let total = Double(shown.reduce(0) { $0 + $1.bytes })
            let width = geo.size.width - CGFloat(max(0, shown.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(shown) { segment in
                    // The last segment takes what is left, so small ones can keep a visible width.
                    Rectangle()
                        .fill(segment.color)
                        .frame(minWidth: 0, maxWidth: segment.id == shown.last?.id
                               ? .infinity
                               : max(3, width * Double(segment.bytes) / total))
                        .help("\(segment.title): \(ByteFormatting.string(from: segment.bytes))")
                }
            }
        }
        .smoothly(segments.map(\.bytes))
        .frame(height: 14)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .accessibilityHidden(true)
    }

    private var legend: some View {
        HStack(spacing: 0) {
            ForEach(segments) { segment in
                HStack(spacing: 5) {
                    Circle().fill(segment.color)
                        .overlay { if segment.title == "Free" { Circle().strokeBorder(SweepitColor.trackEdge, lineWidth: 0.5) } }
                        .frame(width: 8, height: 8)
                    Text(segment.title).foregroundStyle(SweepitColor.muted)
                    Text(ByteFormatting.compactMenuBar(from: segment.bytes))
                        .fontWeight(.medium)
                        .monospacedDigit()
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
                if segment.id != segments.last?.id { Spacer(minLength: 6) }
            }
        }
        .font(.subheadline)
    }
}

/// What the last clean did, until it is dismissed.
private struct CleanResultNotice: View {
    let summary: ReclaimRunSummary
    let onViewLog: () -> Void
    let onDismiss: () -> Void

    private var wasStopped: Bool { summary.wasStopped }

    var body: some View {
        NoticeCard(systemImage: symbol, color: color, title: title, message: message) {
            HStack(spacing: 8) {
                Button("View log", action: onViewLog)
                    .linkButton()
                    .fixedSize()
                NoticeDismissButton(help: "Dismiss result", action: onDismiss)
            }
        }
    }

    private var symbol: String {
        if summary.failedCount > 0 { return "exclamationmark" }
        if wasStopped { return "stop.fill" }
        return summary.cleanedCount > 0 ? "checkmark" : "info"
    }

    private var color: Color {
        if summary.failedCount > 0 { return SweepitColor.review }
        return wasStopped || summary.cleanedCount == 0 ? SweepitColor.manual : SweepitColor.safe
    }

    private var title: String {
        if wasStopped { return "Cleaning stopped" }
        return removedText ?? (summary.cleanedCount > 0 ? "Cleaning finished" : "Nothing was cleaned")
    }

    /// Space that is free now and space still held by the Trash are never added together.
    private var removedText: String? {
        let freed = ByteFormatting.string(from: summary.bytesFreedNow)
        let trashed = ByteFormatting.string(from: summary.bytesMovedToTrash)
        return switch (summary.bytesFreedNow > 0, summary.bytesMovedToTrash > 0) {
        case (true, true): "\(freed) freed, \(trashed) in the Trash"
        case (true, false): "\(freed) freed"
        case (false, true): "\(trashed) moved to the Trash"
        case (false, false): nil
        }
    }

    private var message: String {
        let counts = summary.targetCounts.text(deleted: "cleared")
        let countText = counts.isEmpty ? "No changes made" : counts
        guard wasStopped, let removedText else { return countText }
        return "\(removedText)\n\(countText)"
    }
}

/// Small cross that closes a notice card.
struct NoticeDismissButton: View {
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SweepitColor.muted)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The cross, not its larger click area, lines up with the card's content edge.
        .padding(.trailing, -7)
        .help(help)
        .accessibilityLabel(help)
    }
}

extension ReclaimTargetCounts {
    /// "3 cleared, 1 partly removed, 2 failed", or empty when nothing was attempted.
    func text(deleted deletedVerb: String) -> String {
        [
            (deleted, deletedVerb),
            (trashed, "moved to the Trash"),
            (partly, "partly removed"),
            (skipped, "skipped"),
            (failed, "failed"),
            (notCleaned, "not cleaned")
        ]
        .filter { $0.0 > 0 }
        .map { "\($0.0) \($0.1)" }
        .joined(separator: ", ")
    }
}
