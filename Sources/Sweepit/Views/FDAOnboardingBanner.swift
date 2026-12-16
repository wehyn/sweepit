import SwiftUI

/// Non-blocking onboarding banner prompting the user to grant Full Disk Access for complete scans.
struct FDAOnboardingBanner: View {
    let onOpenSettings: () -> Void
    let onRecheck: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(SweepitColor.review)
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(SweepitColor.review.opacity(0.15))
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text("Full Disk Access needed for deep scans")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Grant access in System Settings so Sweepit can inspect caches, logs, and protected app folders.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Dismiss for now")
            }

            HStack(spacing: 8) {
                Button("Open System Settings", action: onOpenSettings)
                    .buttonStyle(.borderedProminent)
                    .tint(SweepitColor.review)
                    .controlSize(.small)

                Button("Re-check", action: onRecheck)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.leading, 30)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: SweepitTokens.cardRadius, style: .continuous)
                .fill(SweepitColor.review.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: SweepitTokens.cardRadius, style: .continuous)
                .strokeBorder(SweepitColor.review.opacity(0.28), lineWidth: 0.5)
        )
    }
}
