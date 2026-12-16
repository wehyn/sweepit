import SwiftUI

struct ExploreTabView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: SweepitTokens.stackGap) {
            Picker("Explore mode", selection: $model.exploreSubtab) {
                ForEach(ExploreSubtab.allCases) { subtab in
                    Text(subtab.title).tag(subtab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(spacing: 10) {
                switch model.exploreSubtab {
                case .diskMap:
                    Image(systemName: "square.grid.3x3.topleft.filled")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(SweepitColor.safe)
                    Text("Disk map treemap")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("Zoomable squarified treemap with a bottom inspector bar for revealing in Finder or queuing items to Clean (Milestone 5).")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)

                case .apps:
                    Image(systemName: "app.badge.checkmark")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(SweepitColor.review)
                    Text("Installed apps & leftovers")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("Expandable App, Data, and Cache breakdown with one-click cache purge and leftover-aware Trash uninstall (Milestone 6).")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .sweepitCard(padding: 18)
        }
    }
}
