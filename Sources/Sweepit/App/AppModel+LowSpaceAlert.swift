import Foundation
import SweepitCore
import UserNotifications

/// Lets the banner show while Sweepit's panel is open. The check runs on status refreshes, which
/// usually happen with the panel frontmost, where macOS would otherwise suppress the banner.
/// Stateless, so sharing one instance across threads is safe.
private final class ForegroundNotificationPresenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = ForegroundNotificationPresenter()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

/// Posts the low-space notification. Only usable from the bundled Sweepit.app:
/// `UNUserNotificationCenter` requires a bundle identifier and traps without one (`swift run`).
enum LowSpaceNotifier {
    static var isAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private static func center() -> UNUserNotificationCenter {
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil {
            center.delegate = ForegroundNotificationPresenter.shared
        }
        return center
    }

    /// Asks for permission. Called only when the user turns the alert on.
    static func requestAuthorization() async -> Bool {
        guard isAvailable else { return false }
        do {
            return try await center().requestAuthorization(options: [.alert, .sound])
        } catch {
            return false
        }
    }

    static func post(freeBytes: Int64, threshold: LowSpaceThreshold) async {
        guard isAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = "Low disk space"
        content.body = "\(ByteFormatting.string(from: freeBytes)) free, below your \(threshold.title) warning. Open Sweepit to free up space."
        let request = UNNotificationRequest(identifier: "sweepit.low-space", content: content, trigger: nil)
        try? await center().add(request)
    }
}

// MARK: - Low-space alert

extension AppModel {
    /// Runs on the existing status refresh (`refreshStatus`), not on a timer of its own.
    func checkLowSpaceAlert() {
        guard insights.lowSpaceAlertEnabled, volume.totalBytes > 0 else { return }
        let threshold = insights.lowSpaceThreshold
        let freeBytes = volume.availableBytes
        let shouldNotify = insights.lowSpaceState.evaluate(freeBytes: freeBytes, threshold: threshold)
        settings.lowSpaceAlertLatched = insights.lowSpaceState.isLatched
        if shouldNotify {
            Task { await LowSpaceNotifier.post(freeBytes: freeBytes, threshold: threshold) }
        }
    }

    var lowSpaceAlertAvailable: Bool {
        LowSpaceNotifier.isAvailable
    }

    /// Turning on asks for notification permission first and stays off if it is refused.
    func setLowSpaceAlertEnabled(_ enabled: Bool) {
        insights.notificationMessage = nil
        guard enabled else {
            insights.lowSpaceAlertEnabled = false
            settings.lowSpaceAlertEnabled = false
            return
        }
        guard LowSpaceNotifier.isAvailable else {
            insights.notificationMessage = "Available when run as Sweepit.app"
            return
        }
        Task { [weak self] in
            let granted = await LowSpaceNotifier.requestAuthorization()
            guard let self else { return }
            guard granted else {
                self.insights.notificationMessage = "Allow notifications for Sweepit in System Settings"
                return
            }
            self.insights.lowSpaceAlertEnabled = true
            self.settings.lowSpaceAlertEnabled = true
            self.rearmLowSpaceAlert()
            self.checkLowSpaceAlert()
        }
    }

    func setLowSpaceThreshold(_ threshold: LowSpaceThreshold) {
        guard threshold != insights.lowSpaceThreshold else { return }
        insights.lowSpaceThreshold = threshold
        settings.lowSpaceThreshold = threshold
        rearmLowSpaceAlert()
        checkLowSpaceAlert()
    }

    private func rearmLowSpaceAlert() {
        insights.lowSpaceState = LowSpaceAlertState()
        settings.lowSpaceAlertLatched = false
    }
}
