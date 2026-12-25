import AppKit
import Observation

/// A running app that was just looked up, with the ways to end it.
@MainActor
public struct RunningAppHandle {
    public let instance: AppInstance
    public let quit: () -> Void
    public let forceQuit: () -> Void

    public init(instance: AppInstance, quit: @escaping () -> Void, forceQuit: @escaping () -> Void) {
        self.instance = instance
        self.quit = quit
        self.forceQuit = forceQuit
    }

    /// Everything goes through `NSRunningApplication`, which stays tied to the app it was made for.
    public static func live(pid: Int32) -> RunningAppHandle? {
        guard let app = NSRunningApplication(processIdentifier: pid),
              let startTime = AppUsageMonitor.startTime(pid: pid),
              !app.isTerminated,
              !AppProtection.isProtected(pid: pid, bundleID: app.bundleIdentifier, bundlePath: app.bundleURL?.path ?? "")
        else { return nil }
        return RunningAppHandle(
            instance: AppInstance(pid: pid, startTime: startTime, bundleID: app.bundleIdentifier),
            // Whether it worked is judged by the app closing, not by the request being delivered.
            quit: { _ = app.terminate() },
            forceQuit: { _ = app.forceTerminate() }
        )
    }
}

/// Quits apps on request. Force quitting is a separate step that only `confirmForceQuit(_:)` takes.
@MainActor
@Observable
public final class AppQuitter {
    public enum Phase: Equatable, Sendable {
        case quitting
        /// Asked to quit but still open, often because it is asking about unsaved work.
        case stillOpen
        case forceQuitting
        case failed
        /// Has closed, which the next reading of the running apps will confirm.
        case closed
    }

    private struct Attempt {
        let id = UUID()
        let instances: Set<AppInstance>
        var phase: Phase
    }

    /// App waiting for the user to confirm a force quit.
    public private(set) var pendingForceQuit: AppResourceUsage?
    private var attempts: [AppResourceUsage.ID: Attempt] = [:]

    @ObservationIgnored private let lookUp: @MainActor (Int32) -> RunningAppHandle?
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private let resultLifetime: Duration
    @ObservationIgnored private let pollInterval: Duration

    /// - Parameters:
    ///   - patience: How long an app gets to close before Force quit is offered.
    ///   - resultLifetime: How long a result stays before the row offers a plain Quit again.
    public init(
        lookUp: @escaping @MainActor (Int32) -> RunningAppHandle? = RunningAppHandle.live,
        patience: Duration = .seconds(5),
        resultLifetime: Duration = .seconds(60),
        pollInterval: Duration = .milliseconds(200)
    ) {
        self.lookUp = lookUp
        self.patience = patience
        self.resultLifetime = resultLifetime
        self.pollInterval = pollInterval
    }

    /// State of the last attempt, unless the app was opened again since.
    public func phase(for app: AppResourceUsage) -> Phase? {
        guard let attempt = attempts[app.id], !attempt.instances.isDisjoint(with: app.instances) else { return nil }
        return attempt.phase
    }

    /// Asks the app to quit, as its own Quit menu item does.
    @discardableResult
    public func quit(_ app: AppResourceUsage) -> Task<Void, Never>? {
        end(app, during: .quitting, ifStillOpen: .stillOpen) { $0.quit() }
    }

    public func requestForceQuit(_ app: AppResourceUsage) {
        guard let app = forceQuittable(app) else { return }
        pendingForceQuit = app
    }

    /// The app if it was asked to quit and is still open, limited to the copies that were asked:
    /// one opened since must not be forced to.
    private func forceQuittable(_ app: AppResourceUsage) -> AppResourceUsage? {
        guard phase(for: app) == .stillOpen, let attempt = attempts[app.id] else { return nil }
        return app.limited(to: attempt.instances)
    }

    public func cancelForceQuit() {
        pendingForceQuit = nil
    }

    /// Withdraws the question when the app has closed by itself in the meantime.
    public func cancelForceQuitIfClosed(in apps: [AppResourceUsage]) {
        guard let pending = pendingForceQuit else { return }
        let open = apps.first { $0.id == pending.id }?.instances ?? []
        if Set(open).isDisjoint(with: pending.instances) { pendingForceQuit = nil }
    }

    /// Force quits the app the user was asked about. The dialog passes it in, because closing the dialog
    /// may clear `pendingForceQuit` before its button acts.
    @discardableResult
    public func confirmForceQuit(_ app: AppResourceUsage) -> Task<Void, Never>? {
        pendingForceQuit = nil
        guard let app = forceQuittable(app) else { return nil }
        return end(app, during: .forceQuitting, ifStillOpen: .failed) { $0.forceQuit() }
    }

    private func end(
        _ app: AppResourceUsage,
        during phase: Phase,
        ifStillOpen: Phase,
        using action: (RunningAppHandle) -> Void
    ) -> Task<Void, Never>? {
        guard app.canQuit, ![.quitting, .forceQuitting].contains(self.phase(for: app)) else { return nil }
        let attempt = Attempt(instances: Set(app.instances), phase: phase)
        attempts[app.id] = attempt

        for instance in app.instances {
            if let handle = handle(for: instance, of: app) { action(handle) }
        }

        return Task {
            let deadline = ContinuousClock.now + patience
            while isOpen(app), ContinuousClock.now < deadline {
                try? await Task.sleep(for: pollInterval)
            }
            guard attempts[app.id]?.id == attempt.id else { return }
            guard isOpen(app) else {
                attempts[app.id]?.phase = .closed
                if pendingForceQuit?.id == app.id { pendingForceQuit = nil }
                expire(attempt.id, of: app.id)
                return
            }
            attempts[app.id]?.phase = ifStillOpen
            expire(attempt.id, of: app.id)
        }
    }

    private func expire(_ attemptID: UUID, of appID: AppResourceUsage.ID) {
        Task { [weak self, resultLifetime] in
            repeat {
                try? await Task.sleep(for: resultLifetime)
            } while self?.pendingForceQuit?.id == appID
            guard let self, attempts[appID]?.id == attemptID else { return }
            attempts[appID] = nil
        }
    }

    private func isOpen(_ app: AppResourceUsage) -> Bool {
        app.instances.contains { handle(for: $0, of: app) != nil }
    }

    /// Looks the app up again and only accepts the very same one: a PID may belong to something else by now.
    private func handle(for instance: AppInstance, of app: AppResourceUsage) -> RunningAppHandle? {
        guard let handle = lookUp(instance.pid), handle.instance == instance,
              !AppProtection.isProtected(pid: instance.pid, bundleID: handle.instance.bundleID, bundlePath: app.bundlePath)
        else { return nil }
        return handle
    }
}
