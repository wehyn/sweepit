import Observation
import SweepitCore

/// Apps by memory and by CPU on the Mac status page.
@MainActor
@Observable
final class AppUsageState {
    /// Nil until the first reading.
    private(set) var latest: AppUsageSnapshot?
    private(set) var byMemory = SteadyAppList()
    private(set) var byCPU = SteadyAppList()
    let quitter: AppQuitter
    /// The pointer is over the list with Quit buttons, so its rows must stay where they are.
    @ObservationIgnored var isPointerOverList = false

    @ObservationIgnored private let monitor: AppUsageMonitor
    @ObservationIgnored private var task: Task<Void, Never>?

    init(monitor: AppUsageMonitor, quitter: AppQuitter) {
        self.monitor = monitor
        self.quitter = quitter
    }

    func setPolling(_ isPolling: Bool) {
        guard isPolling != (task != nil) else { return }
        task?.cancel()
        task = nil
        isPointerOverList = false
        guard isPolling else {
            quitter.cancelForceQuit()
            return
        }
        // Rows from the last visit are out of date.
        latest = nil
        byMemory = SteadyAppList()
        byCPU = SteadyAppList()
        let monitor = monitor
        task = Task { [weak self] in
            for await snapshot in monitor.snapshots() {
                guard !Task.isCancelled, let self else { return }
                self.show(snapshot)
            }
        }
    }

    private func show(_ snapshot: AppUsageSnapshot) {
        latest = snapshot
        quitter.cancelForceQuitIfClosed(in: snapshot.apps)
        byMemory.update(snapshot.apps, margin: 0.1, isHeld: isPointerOverList || quitter.pendingForceQuit != nil) {
            Double($0.memoryBytes)
        }
        // CPU use swings much more than memory. The extra point keeps idle apps from trading places.
        byCPU.update(snapshot.apps, margin: 0.3) { $0.cpuPercent + 1 }
    }
}

extension AppModel {
    /// Reading every process is only worth it while the page showing the result is open.
    func updateAppUsagePolling() {
        appUsage.setPolling(isPanelVisible && page == .macStatus)
    }
}
