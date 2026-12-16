import AppKit
import SweepitCore
import SwiftUI

struct CleanTabView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: SweepitTokens.stackGap) {
            storageCard

            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(model.totalReclaimableBytes > 0
                             ? ByteFormatting.string(from: model.totalReclaimableBytes)
                             : "0 GB")
                            .font(.system(size: 28, weight: .semibold))
                            .monospacedDigit()
                        Text("reclaimable")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    Text("Probes connect in Milestone 2 · real volume space shown above")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 2)

            VStack(spacing: 8) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(SweepitColor.safe)

                Text("Ready for storage probes")
                    .font(.system(size: 13.5, weight: .semibold))

                Text("Caches, logs, Trash, Xcode DerivedData, and package manager stores will appear here grouped into Safe, Review, and Managed by macOS.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 340)

                HStack(spacing: 12) {
                    riskPill(color: SweepitColor.safe, title: RiskTier.safe.title)
                    riskPill(color: SweepitColor.review, title: RiskTier.review.title)
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .sweepitCard(padding: 14)

            HStack {
                Text("No items selected")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Review & clean…") {}
                    .buttonStyle(.borderedProminent)
                    .tint(SweepitColor.safeButton)
                    .controlSize(.regular)
                    .disabled(true)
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
    }

    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: model.volume.mountPath))
                    .resizable()
                    .frame(width: 26, height: 26)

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
                let safeFrac = Double(model.reclaimableSafeBytes) / total
                let revFrac = Double(model.reclaimableReviewBytes) / total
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
                            .frame(width: max(3, geo.size.width * safeFrac))
                    }
                    if revFrac > 0 {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(SweepitColor.review)
                            .frame(width: max(3, geo.size.width * revFrac))
                    }
                    if freeFrac > 0 {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(SweepitColor.track)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(height: 9)

            HStack(spacing: 12) {
                legendItem(color: SweepitColor.kept, title: "Used", value: ByteFormatting.string(from: model.volume.usedBytes))
                legendItem(color: SweepitColor.track, title: "Free", value: ByteFormatting.string(from: model.volume.availableBytes))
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
                    Text("30-day free-space history will record automatically after scans begin.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }
        }
        .sweepitCard()
    }

    private func legendItem(color: Color, title: String, value: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 8, height: 8)
            Text(title)
                .foregroundStyle(.secondary)
            Text(value)
                .fontWeight(.medium)
                .monospacedDigit()
        }
        .font(.system(size: 11.5))
    }

    private func riskPill(color: Color, title: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(SweepitColor.controlFill))
    }
}
