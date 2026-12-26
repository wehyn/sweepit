import SwiftUI

/// Non-blocking notice asking for Full Disk Access, without which a scan misses some folders.
struct FDAOnboardingBanner: View {
    let isBundledApp: Bool
    let onOpenSettings: () -> Void
    let onRevealApp: () -> Void
    let onRecheck: () -> Void
    let onDismiss: () -> Void

    // Same look as `NoticeCard`, which has no room for a row of buttons under the text.
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            TileIcon(systemImage: "lock", color: SweepitColor.review)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sweepit can't see everything")
                            .font(.headline)
                        Text(instructions)
                            .font(.subheadline)
                            .foregroundStyle(SweepitColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    NoticeDismissButton(help: "Dismiss for now", action: onDismiss)
                }

                HStack(spacing: 8) {
                    Button("Open Settings", action: onOpenSettings)
                    if isBundledApp {
                        Button("Reveal app", action: onRevealApp)
                            .help("Show Sweepit in Finder, ready to drag into the list")
                    }
                    Button("Check again", action: onRecheck)
                }
                .panelButton(.row)
            }
        }
        .padding(.horizontal, SweepitTokens.cardPadding)
        .padding(.vertical, 12)
        .background(SweepitColor.review.opacity(0.15))
        .sweepitCard(padding: 0)
    }

    private var instructions: String {
        isBundledApp
            ? "Turn on Full Disk Access to scan all folders. In System Settings, click + or drag Sweepit.app in."
            : "Turn on Full Disk Access to scan all folders. Run Sweepit.app, then click + in System Settings to add it."
    }
}
