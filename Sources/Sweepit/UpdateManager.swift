import AppKit
import Sparkle
import SweepitCore

@MainActor
final class UpdateManager: NSObject, ObservableObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    static let shared = UpdateManager()
    let gate = UpdateGate()
    private var controller: SPUStandardUpdaterController?
    @Published private(set) var canCheck = false
    @Published private(set) var checks = false
    @Published private(set) var installs = false
    var isConfigured: Bool { controller != nil }

    func start() {
        let bundle = Bundle.main
        guard controller == nil, UpdatePolicy.isConfigured(bundle: bundle.bundleURL, info: bundle.infoDictionary ?? [:])
        else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$checks)
        updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$installs)
        controller.startUpdater()
    }

    @Published private(set) var showReminder = false
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                  state: SPUUserUpdateState) {
        showReminder = !state.userInitiated
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        showReminder = false
    }

    func standardUserDriverWillFinishUpdateSession() {
        showReminder = false
    }

    func setChecks(_ enabled: Bool) {
        if !enabled { setInstalls(false) }
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func setInstalls(_ enabled: Bool) {
        controller?.updater.automaticallyDownloadsUpdates = enabled && checks
    }

    func checkForUpdates() {
        guard canCheck, !gate.cleaning else { return }
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if gate.cleaning {
            throw NSError(domain: "com.wehyn.sweepit.updates", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Try again when cleaning finishes."])
        }
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        gate.postpone(installHandler)
    }
}
