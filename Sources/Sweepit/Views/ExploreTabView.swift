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

            switch model.exploreSubtab {
            case .diskMap:
                DiskMapView(model: model)

            case .apps:
                VStack(spacing: 10) {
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .sweepitCard(padding: 18)
            }
        }
    }
}
