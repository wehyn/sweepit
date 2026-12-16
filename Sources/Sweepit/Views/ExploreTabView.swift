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
                AppsExploreView(model: model)
            }
        }
    }
}
