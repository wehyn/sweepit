import AppKit
import SweepitCore
import SwiftUI

struct CleanTabView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: SweepitTokens.stackGap) {
            storageCard

            if let summary = model.lastCleanSummary {
                postCleanBanner(summary)
            }

            reclaimableHeader

            if model.scanSnapshot.items.isEmpty {
                emptyOrScanningCard
            } else {
                groupedItemsList
            }

            bottomTray
        }
        .sheet(isPresented: $model.isShowingCleanConfirmation) {
            CleanConfirmationSheet(
                items: model.selectedItems,
                trashReviewItems: model.trashReviewItems,
                runningAppConflicts: model.runningAppConflicts,
                isCleaning: model.isCleaning,
                progress: model.cleanProgress,
                onCancel: {
                    if !model.isCleaning {
                        model.isShowingCleanConfirmation = false
                    }
                },
                onConfirm: {
                    model.executeClean()
                }
            )
            .interactiveDismissDisabled(model.isCleaning)
        }
    }

    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: model.volume.mountPath))
                    .resizable()
                    .frame(width: 24, height: 24)

                VStack(alignment: .leading, spacing: 1) {
                    HStack {
                        Text(model.volume.name)
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                model.isTrendExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(model.isTrendExpanded ? "Hide trend" : "30d trend")
                                Image(systemName: model.isTrendExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(SweepitColor.safe)
                        }
                        .buttonStyle(.plain)
                    }

                    Text("\(ByteFormatting.string(from: model.volume.availableBytes)) free of \(ByteFormatting.string(from: model.volume.totalBytes))")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            GeometryReader { geo in
                let total = max(1, Double(model.volume.totalBytes))
                let safeFrac = min(1, Double(model.reclaimableSafeBytes) / total)
                let revFrac = min(max(0, 1 - safeFrac), Double(model.reclaimableReviewBytes) / total)
                let keptFrac = max(0, model.volume.usedFraction - safeFrac - revFrac)
                let freeFrac = max(0, 1 - keptFrac - safeFrac - revFrac)

                HStack(spacing: 2) {
                    if keptFrac > 0 {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(SweepitColor.kept)
                            .frame(width: max(3, geo.size.width * keptFrac))
                    }
                    if safeFrac > 0 {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(SweepitColor.safe)
                            .frame(width: max(4, geo.size.width * safeFrac))
                    }
                    if revFrac > 0 {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(SweepitColor.review)
                            .frame(width: max(4, geo.size.width * revFrac))
                    }
                    if freeFrac > 0 {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(SweepitColor.track)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(height: 9)

            HStack(spacing: 11) {
                legendItem(color: SweepitColor.kept, title: "Kept", value: ByteFormatting.compactMenuBar(from: max(0, model.volume.usedBytes - model.totalReclaimableBytes)))
                if model.reclaimableSafeBytes > 0 {
                    legendItem(color: SweepitColor.safe, title: "Safe", value: ByteFormatting.compactMenuBar(from: model.reclaimableSafeBytes))
                }
                if model.reclaimableReviewBytes > 0 {
                    legendItem(color: SweepitColor.review, title: "Review", value: ByteFormatting.compactMenuBar(from: model.reclaimableReviewBytes))
                }
                Spacer()
                Text("\(model.volume.usedPercent)% used")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if model.isTrendExpanded {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "chart.xyaxis.line")
                        .foregroundStyle(SweepitColor.safe)
                    Text("30-day free-space history records automatically in Milestone 7.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 1)
            }
        }
        .sweepitCard(padding: 11)
    }

    private func postCleanBanner(_ summary: ReclaimRunSummary) -> some View {
        let hasWarnings = summary.skippedCount > 0 || summary.failedCount > 0
        let accent = summary.failedCount > 0 ? SweepitColor.review : SweepitColor.safe
        let iconName: String = if summary.failedCount > 0 {
            "exclamationmark.triangle.fill"
        } else if summary.totalBytesFreed > 0 {
            "checkmark.circle.fill"
        } else {
            "info.circle.fill"
        }

        let headline = summary.totalBytesFreed > 0
            ? "Freed \(ByteFormatting.string(from: summary.totalBytesFreed))"
            : "Clean complete"

        var parts: [String] = []
        if summary.deletedCount > 0 {
            parts.append("\(summary.deletedCount) cleared")
        }
        if summary.trashedCount > 0 {
            parts.append("\(summary.trashedCount) moved to Trash")
        }
        if summary.skippedCount > 0 {
            parts.append("\(summary.skippedCount) skipped")
        }
        if summary.failedCount > 0 {
            parts.append("\(summary.failedCount) failed")
        }
        let detail = parts.isEmpty ? "No changes made" : parts.joined(separator: " · ")

        return HStack(alignment: .center, spacing: 8) {
            Image(systemName: iconName)
                .font(.system(size: 13.5))
                .foregroundStyle(accent)

            VStack(alignment: .leading, spacing: 1) {
                Text(headline)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button("View log") {
                model.openOperationLog()
            }
            .buttonStyle(.link)
            .font(.system(size: 11.5, weight: .medium))

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    model.dismissCleanSummary()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss summary")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(accent.opacity(hasWarnings ? 0.12 : 0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(accent.opacity(0.28), lineWidth: 0.5)
        )
    }

    private var reclaimableHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(ByteFormatting.string(from: model.totalReclaimableBytes))
                        .font(.system(size: 27, weight: .semibold))
                        .monospacedDigit()
                    Text("reclaimable")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }

                Text(reclaimableBreakdownText)
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !model.scanSnapshot.items(for: .review).isEmpty {
                Button(model.isOnlySafeSelected ? "Include review" : "Safe only") {
                    model.toggleSafeVsAllPreset()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 2)
    }

    private var reclaimableBreakdownText: String {
        if model.isScanning && model.scanSnapshot.items.isEmpty {
            return "Scanning caches, logs, Trash, and developer stores…"
        }
        let safe = ByteFormatting.string(from: model.reclaimableSafeBytes)
        let review = ByteFormatting.string(from: model.reclaimableReviewBytes)
        let places = model.scanSnapshot.cleanableItemCount
        return "\(safe) safe · \(review) review · \(places) places"
    }

    private var groupedItemsList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach([RiskTier.safe, RiskTier.review], id: \.self) { tier in
                    let items = model.scanSnapshot.items(for: tier)
                    if !items.isEmpty {
                        groupSection(tier: tier, items: items)
                    }
                }

                let manualItems = model.scanSnapshot.items(for: .manual)
                if !manualItems.isEmpty {
                    manualSection(items: manualItems)
                }
            }
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func groupSection(tier: RiskTier, items: [ScanItem]) -> some View {
        let tierBytes = items.reduce(0) { $0 + $1.bytes }
        let color = tier == .safe ? SweepitColor.safe : SweepitColor.review

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(color)
                    .frame(width: 7.5, height: 7.5)
                Text(tier.title)
                    .font(.system(size: 12, weight: .semibold))
                Text(ByteFormatting.string(from: tierBytes))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text("· \(tier.actionHint)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button(model.isAllSelected(in: tier) ? "Deselect all" : "Select all") {
                    model.toggleAll(in: tier)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(SweepitColor.safe)
            }
            .padding(.horizontal, 2)
            .padding(.top, 2)

            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Divider()
                            .padding(.leading, 60)
                    }
                    ScanItemRowView(
                        item: item,
                        selectionState: model.selectionState(for: item),
                        selectedBytes: model.selectedBytes(for: item),
                        isExpanded: model.expandedItemIDs.contains(item.id),
                        selectedChildIDs: model.selectedChildIDs,
                        onToggle: { model.toggleSelection(for: item) },
                        onToggleExpand: {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                model.toggleExpanded(for: item)
                            }
                        },
                        onToggleChild: { child in model.toggleChildSelection(child) },
                        onReveal: { model.revealInFinder(item) },
                        onRevealChild: { child in model.revealPathInFinder(child.path) }
                    )
                }
            }
            .background(
                RoundedRectangle(cornerRadius: SweepitTokens.cardRadius, style: .continuous)
                    .fill(SweepitColor.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SweepitTokens.cardRadius, style: .continuous)
                    .strokeBorder(SweepitColor.hairline, lineWidth: 0.5)
            )
        }
    }

    private func manualSection(items: [ScanItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                HStack(spacing: 9) {
                    ScanItemIconView(hint: item.iconHint, size: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(item.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text("macOS")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: SweepitTokens.cardRadius, style: .continuous)
                .fill(SweepitColor.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SweepitTokens.cardRadius, style: .continuous)
                .strokeBorder(SweepitColor.hairline, lineWidth: 0.5)
        )
        .padding(.top, 2)
    }

    private var emptyOrScanningCard: some View {
        VStack(spacing: 8) {
            if model.isScanning {
                ProgressView()
                    .controlSize(.small)
                Text("Scanning storage locations…")
                    .font(.system(size: 13, weight: .semibold))
                Text("Checking caches, logs, Trash, Xcode, and package managers.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(SweepitColor.safe)
                Text("Disk looks clean")
                    .font(.system(size: 13.5, weight: .semibold))
                Text("No caches, old logs, or installers over 1 MB were found.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sweepitCard(padding: 16)
    }

    private var bottomTray: some View {
        HStack {
            if model.selectedItems.isEmpty {
                Text("Select items to review")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 4) {
                    Text(ByteFormatting.string(from: model.selectedBytes))
                        .font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit()
                    Text("· \(model.selectedLeafCount) selected")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button(model.selectedItems.isEmpty ? "Clean…" : "Clean \(ByteFormatting.compactMenuBar(from: model.selectedBytes))…") {
                model.openCleanConfirmation()
            }
            .buttonStyle(.borderedProminent)
            .tint(SweepitColor.safeButton)
            .controlSize(.regular)
            .disabled(model.selectedItems.isEmpty || model.isCleaning)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(SweepitColor.cardFill)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(SweepitColor.hairline)
                .frame(height: 0.5)
        }
        .padding(.horizontal, -SweepitTokens.outerPadding)
        .padding(.bottom, -SweepitTokens.outerPadding)
    }

    private func legendItem(color: Color, title: String, value: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 7.5, height: 7.5)
            Text(title)
                .foregroundStyle(.secondary)
            Text(value)
                .fontWeight(.medium)
                .monospacedDigit()
        }
        .font(.system(size: 11))
    }
}

private struct ScanItemRowView: View {
    let item: ScanItem
    let selectionState: SelectionState
    let selectedBytes: Int64
    let isExpanded: Bool
    let selectedChildIDs: Set<String>
    let onToggle: () -> Void
    let onToggleExpand: () -> Void
    let onToggleChild: (ScanChildItem) -> Void
    let onReveal: () -> Void
    let onRevealChild: (ScanChildItem) -> Void

    @State private var isHovered = false

    private var hasChildren: Bool {
        !item.children.isEmpty
    }

    private var checkboxIcon: String {
        switch selectionState {
        case .all: "checkmark.square.fill"
        case .partial: "minus.square.fill"
        case .none: "square"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Button(action: onToggle) {
                    Image(systemName: checkboxIcon)
                        .font(.system(size: 14.5))
                        .foregroundStyle(selectionState == .none ? Color.secondary : SweepitColor.safeButton)
                }
                .buttonStyle(.plain)

                ScanItemIconView(hint: item.iconHint, size: 22)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(item.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        if item.requiresAdmin {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }
                        if hasChildren {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        }
                    }
                    Text(subtitleLine)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if hasChildren {
                        onToggleExpand()
                    } else {
                        onToggle()
                    }
                }

                if isHovered {
                    Button(action: onReveal) {
                        Image(systemName: "folder")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(SweepitColor.controlFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Reveal in Finder")
                }

                Text(ByteFormatting.string(from: item.bytes))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7.5)
            .background(isHovered ? SweepitColor.cardFill : .clear)
            .onHover { hovering in
                isHovered = hovering
            }

            if hasChildren && isExpanded {
                VStack(spacing: 0) {
                    ForEach(Array(item.children.enumerated()), id: \.element.id) { index, child in
                        if index > 0 {
                            Divider()
                                .padding(.leading, 56)
                        }
                        ScanChildRowView(
                            child: child,
                            isSelected: selectedChildIDs.contains(child.id),
                            onToggle: { onToggleChild(child) },
                            onReveal: { onRevealChild(child) }
                        )
                    }
                }
                .background(Color.primary.opacity(0.025))
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(SweepitColor.hairline)
                        .frame(height: 0.5)
                }
            }
        }
    }

    private var subtitleLine: String {
        if hasChildren && selectionState == .partial {
            let pickedCount = item.children.count { selectedChildIDs.contains($0.id) }
            return "\(pickedCount) of \(item.children.count) selected (\(ByteFormatting.string(from: selectedBytes)))"
        }
        return item.subtitle
    }
}

private struct ScanChildRowView: View {
    let child: ScanChildItem
    let isSelected: Bool
    let onToggle: () -> Void
    let onReveal: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggle) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? SweepitColor.safeButton : .secondary)
            }
            .buttonStyle(.plain)

            Image(nsImage: ScanIconProvider.image(for: child))
                .resizable()
                .interpolation(.high)
                .frame(width: 17, height: 17)

            VStack(alignment: .leading, spacing: 0.5) {
                Text(ScanIconProvider.displayTitle(for: child))
                    .font(.system(size: 12))
                    .lineLimit(1)
                if let bundleID = child.bundleIdentifierHint,
                   bundleID != ScanIconProvider.displayTitle(for: child) {
                    Text(bundleID)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggle)

            if isHovered {
                Button(action: onReveal) {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(SweepitColor.controlFill)
                        )
                }
                .buttonStyle(.plain)
                .help("Reveal \(child.title) in Finder")
            }

            Text(ByteFormatting.string(from: child.bytes))
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 32)
        .padding(.trailing, 11)
        .padding(.vertical, 5.5)
        .background(isHovered ? SweepitColor.cardFill : .clear)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
