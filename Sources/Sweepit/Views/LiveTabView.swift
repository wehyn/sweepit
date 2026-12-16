import SwiftUI

struct LiveTabView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform.path.ecg.rectangle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(SweepitColor.live)

            Text("Live system health")
                .font(.system(size: 13.5, weight: .semibold))

            Text("Real-time CPU load, memory pressure, network & SSD throughput, battery power draw, and multi-core scaled top processes (Milestone 4).")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sweepitCard(padding: 18)
    }
}
