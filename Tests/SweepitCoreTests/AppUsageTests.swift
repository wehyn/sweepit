import Foundation
import Synchronization
import Testing
@testable import SweepitCore

private func process(_ pid: Int32, _ path: String?, _ memory: Int64 = 100) -> ProcessReading {
    ProcessReading(pid: pid, startTime: UInt64(pid) * 10, executablePath: path, memoryBytes: memory, cpuNanoseconds: 0)
}

private func running(_ pid: Int32, _ name: String, _ path: String?, id: String? = nil, regular: Bool = true) -> RunningApp {
    RunningApp(pid: pid, bundleID: id ?? "com.example.\(name.lowercased())", name: name, bundlePath: path, isRegular: regular)
}

private func usage(_ name: String, _ value: Int64) -> AppResourceUsage {
    AppResourceUsage(bundlePath: "/Applications/\(name).app", name: name, memoryBytes: value, cpuPercent: 0,
             instances: [AppInstance(pid: 1, startTime: 1, bundleID: nil)], isProtected: false)
}

@Suite("Apps by usage — grouping")
struct AppUsageGroupingTests {
    private func snapshot(_ processes: [ProcessReading], _ apps: [RunningApp]) -> AppUsageSnapshot {
        AppUsageGrouping.snapshot(processes: processes, runningApps: apps) { Double($0.pid) }
    }

    @Test("Helpers and nested app bundles count toward the outermost app")
    func groupsHelpers() throws {
        let helper = "/Applications/Foo.app/Contents/Frameworks/Foo Helper.app"
        let result = snapshot(
            [process(1, "/Applications/Foo.app/Contents/MacOS/Foo", 100),
             process(2, helper + "/Contents/MacOS/Foo Helper", 40),
             process(3, "/Applications/Foo.app/Contents/Resources/tool", 7),
             process(4, "/Applications/Foo.app.old/tool", 1)],
            [running(1, "Fôo", "/Applications/Foo.app"), running(2, "Foo Helper", helper, regular: false)]
        )
        let app = try #require(result.apps.first)
        #expect(result.apps.count == 1)
        #expect(app.name == "Fôo")
        #expect(app.bundlePath == "/Applications/Foo.app")
        #expect(app.memoryBytes == 147)
        #expect(app.cpuPercent == 6)
        // Only the app itself is asked to quit, not its helper.
        #expect(app.instances.map(\.pid) == [1])
        #expect(result.otherMemoryBytes == 1)
    }

    @Test("Simulator has its own row next to Xcode; other apps inside Xcode don't", arguments: [
        ("Simulator", "Contents/Developer/Applications/Simulator.app", "com.apple.iphonesimulator"),
        ("DeviceHub", "Contents/Applications/DeviceHub.app", "com.apple.dt.Devices")
    ])
    func separatesSimulator(name: String, location: String, id: String) throws {
        let xcode = "/Applications/Xcode.app"
        let simulator = "\(xcode)/\(location)"
        let instruments = xcode + "/Contents/Applications/Instruments.app"
        let processes = [process(1, xcode + "/Contents/MacOS/Xcode", 1_000),
                         process(2, "\(simulator)/Contents/MacOS/\(name)", 300),
                         process(3, simulator + "/Contents/XPCServices/Helper.xpc/Contents/MacOS/Helper", 20),
                         process(4, instruments + "/Contents/MacOS/Instruments", 50)]
        let simulatorApp = running(2, name, simulator, id: id)
        let result = snapshot(processes, [running(1, "Xcode", xcode, id: "com.apple.dt.Xcode"), simulatorApp,
                                          running(4, "Instruments", instruments, id: "com.apple.dt.Instruments")])
        #expect(result.apps.count == 2)
        let xcodeRow = try #require(result.apps.first { $0.name == "Xcode" })
        let simulatorRow = try #require(result.apps.first { $0.name == name })
        #expect(xcodeRow.memoryBytes == 1_050)
        #expect(simulatorRow.memoryBytes == 320)
        // Quitting one leaves the other open.
        #expect(xcodeRow.instances.map(\.pid) == [1])
        #expect(simulatorRow.instances.map(\.pid) == [2])
        #expect(simulatorRow.canQuit)

        // Without a path, for example after Xcode was updated while open.
        let withoutPath = snapshot([processes[0], process(2, nil, 300)], [running(1, "Xcode", xcode), simulatorApp])
        #expect(withoutPath.apps.first { $0.name == name }?.memoryBytes == 300)
    }

    @Test("Command-line tools, daemons and tools of an app that isn't open are other processes")
    func leavesOutProcessesWithoutApp() {
        let result = snapshot(
            [process(1, "/usr/local/bin/node", 10), process(2, "/usr/libexec/daemon", 20),
             process(3, "/Applications/Xcode.app/Contents/Developer/usr/bin/git", 30),
             process(4, "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/x", 40),
             process(5, "/System/Library/CoreServices/Agent.app/Contents/MacOS/Agent", 50)],
            [running(4, "Web Content", "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc", regular: false),
             running(5, "Agent", "/System/Library/CoreServices/Agent.app", regular: false)]
        )
        #expect(result.apps.isEmpty)
        #expect(result.otherMemoryBytes == 150)
        #expect(result.otherCPUPercent == 15)
    }

    @Test("Copies with the same name in different places stay separate, two copies of one bundle don't")
    func separatesBundles() {
        let result = snapshot(
            [process(1, "/Applications/A.app/Contents/MacOS/A"), process(2, "/Applications/A.app/Contents/MacOS/A"),
             process(3, "/Users/x/A.app/Contents/MacOS/A")],
            [running(1, "A", "/Applications/A.app"), running(2, "A", "/Applications/A.app"), running(3, "A", "/Users/x/A.app")]
        )
        #expect(result.apps.count == 2)
        #expect(result.apps.first { $0.bundlePath == "/Applications/A.app" }?.instances.map(\.pid) == [1, 2])
    }

    @Test("An open app whose files were removed keeps its row, and other processes without a path are counted")
    func keepsAppsWithoutPath() {
        let result = snapshot(
            [process(1, nil, 30), process(2, "/Applications/Foo.app/Contents/Helper", 5), process(3, nil, 7)],
            [running(1, "Foo", "/Applications/Foo.app")]
        )
        #expect(result.apps.map(\.memoryBytes) == [35])
        #expect(result.apps.first?.instances.map(\.pid) == [1])
        #expect(result.otherMemoryBytes == 7)
    }

    @Test("Extensions, services and other bundles aren't the app being open")
    func ignoresExtensions() throws {
        let foo = "/Applications/Foo.app"
        let sync = foo + "/Contents/PlugIns/Sync.appex"
        let service = "/Library/Services/Thing.service"
        let processes = [process(1, sync + "/Contents/MacOS/Sync", 10), process(2, foo + "/Contents/MacOS/Agent", 5),
                         process(3, foo + "/Contents/MacOS/Foo", 100), process(4, service + "/Contents/MacOS/Thing", 1)]
        let background = [running(1, "Sync", sync, regular: false), running(4, "Thing", service, regular: false),
                          running(2, "Agent", foo + "/Contents/Frameworks/Bar.framework", regular: false)]
        let closed = snapshot(processes, background)
        #expect(closed.apps.isEmpty)
        #expect(closed.otherMemoryBytes == 116)

        let agent = running(2, "Agent", foo, regular: false)
        let app = try #require(snapshot(processes, background + [agent, running(3, "Foo", foo)]).apps.first)
        #expect(app.name == "Foo")
        #expect(app.instances.map(\.pid) == [3])
        #expect(app.memoryBytes == 115)
    }

    @Test("Stops reading processes once nothing reads the stream")
    func stopsReading() async throws {
        let reads = Mutex(0)
        let monitor = AppUsageMonitor(readProcesses: { reads.withLock { $0 += 1 }; return [] }, readRunningApps: { [] })
        for await _ in monitor.snapshots(interval: .milliseconds(5), initialWarmup: .zero) { break }
        try await Task.sleep(for: .milliseconds(100))
        let readsAfterStop = reads.withLock { $0 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(reads.withLock { $0 } == readsAfterStop)
    }

    @Test("Finder is shown but can't be quit; apps that come with macOS can")
    func protectsSystem() throws {
        let finder = "/System/Library/CoreServices/Finder.app"
        let notes = "/System/Applications/Notes.app"
        let result = snapshot(
            [process(1, finder + "/Contents/MacOS/Finder"), process(2, notes + "/Contents/MacOS/Notes")],
            [running(1, "Finder", finder, id: "com.apple.finder"), running(2, "Notes", notes, id: "com.apple.Notes")]
        )
        #expect(try #require(result.apps.first { $0.name == "Finder" }).canQuit == false)
        #expect(try #require(result.apps.first { $0.name == "Notes" }).canQuit)
    }

    @Test("Protects Sweepit, macOS and its interface, but not Safari on its own system volume")
    func protectionRules() {
        func isProtected(_ path: String, id: String? = "com.example.app", pid: Int32 = 1) -> Bool {
            AppProtection.isProtected(pid: pid, bundleID: id, bundlePath: path)
        }
        #expect(isProtected("/Applications/Sweepit.app", id: "com.wehyn.sweepit"))
        #expect(isProtected("/tmp/Sweepit", pid: getpid()))
        #expect(isProtected("/elsewhere/Dock.app", id: "com.apple.dock"))
        #expect(isProtected("/System/Library/CoreServices/loginwindow.app", id: nil))
        #expect(isProtected("/usr/libexec/thing"))
        #expect(isProtected("/System/Volumes/Data/System/Library/CoreServices/Thing.app"))
        #expect(!isProtected("/Applications/Foo.app"))
        #expect(!isProtected("/System/Volumes/Data/Applications/Foo.app"))
        #expect(!isProtected("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app", id: "com.apple.Safari"))
    }

    @Test("Reads this process with a footprint and start time")
    func readsLiveProcesses() throws {
        let own = try #require(AppUsageMonitor.liveProcesses().first { $0.pid == getpid() })
        #expect(own.memoryBytes > 0)
        #expect(own.startTime == AppUsageMonitor.startTime(pid: getpid()))
        #expect(AppUsageMonitor.startTime(pid: Int32.max) == nil)
    }

    @Test("Reports CPU use between readings, and none for a process that took over a PID")
    func monitorsCPU() async throws {
        let monitor = AppUsageMonitor(
            readProcesses: {
                let now = DispatchTime.now().uptimeNanoseconds
                return [
                    ProcessReading(pid: 1, startTime: 1, executablePath: "/bin/busy", memoryBytes: 5, cpuNanoseconds: now),
                    ProcessReading(pid: 2, startTime: now, executablePath: "/bin/new", memoryBytes: 5, cpuNanoseconds: now * 100)
                ]
            },
            readRunningApps: { [] }
        )
        var first: AppUsageSnapshot?
        for await snapshot in monitor.snapshots(initialWarmup: .milliseconds(100)) {
            first = snapshot
            break
        }
        let snapshot = try #require(first)
        #expect(snapshot.otherMemoryBytes == 10)
        // About 100%, with room for a busy machine. Counting the new process would add about 10,000%.
        #expect(snapshot.otherCPUPercent > 10 && snapshot.otherCPUPercent < 1_000)
    }
}

@Suite("Apps by usage — steady order")
struct SteadyAppListTests {
    private func update(_ list: inout SteadyAppList, _ apps: [AppResourceUsage], held: Bool = false) {
        list.update(apps, margin: 0.1, isHeld: held) { Double($0.memoryBytes) }
    }

    @Test("Starts largest first and only reorders on a clear difference")
    func ordersSteadily() {
        var list = SteadyAppList()
        update(&list, [usage("C", 100), usage("A", 300), usage("B", 200)])
        #expect(list.apps.map(\.name) == ["A", "B", "C"])
        update(&list, [usage("A", 300), usage("B", 320), usage("C", 100)])
        #expect(list.apps.map(\.name) == ["A", "B", "C"])
        #expect(list.apps[1].memoryBytes == 320)
        update(&list, [usage("A", 300), usage("B", 200), usage("C", 400)])
        #expect(list.apps.map(\.name) == ["C", "A", "B"])
        update(&list, [usage("C", 400), usage("B", 200), usage("D", 250)])
        #expect(list.apps.map(\.name) == ["C", "D", "B"])
    }

    @Test("Small gaps between neighbours can't hide the largest app")
    func ordersChainOfSmallGaps() {
        var list = SteadyAppList()
        let names = ["A", "B", "C", "D", "E", "F"]
        update(&list, names.map { usage($0, 100) })
        let latest = zip(names, [100, 109, 119, 130, 142, 155]).map { usage($0, Int64($1)) }
        update(&list, latest)
        #expect(list.apps.prefix(2).contains { $0.name == "F" })
        for (index, app) in list.apps.enumerated() {
            #expect(list.apps[..<index].allSatisfy { Double(app.memoryBytes) <= Double($0.memoryBytes) * 1.1 })
        }
        let settled = list.apps
        update(&list, latest)
        #expect(list.apps == settled)
    }

    @Test("Nothing moves while held: closed apps keep their row and new ones go last")
    func holdsRows() {
        var list = SteadyAppList()
        update(&list, [usage("A", 300), usage("B", 200), usage("C", 100)])
        update(&list, [usage("A", 300), usage("C", 900), usage("D", 999)], held: true)
        #expect(list.apps.map(\.name) == ["A", "B", "C", "D"])
        #expect(list.apps[1].isClosed && !list.apps[1].canQuit)
        update(&list, [usage("A", 300), usage("C", 900), usage("D", 999)])
        #expect(list.apps.map(\.name) == ["C", "D", "A"] || list.apps.map(\.name) == ["D", "C", "A"])
    }

    @Test("Equal apps have a fixed order")
    func breaksTies() {
        var list = SteadyAppList()
        update(&list, [usage("B", 1), usage("A", 1), usage("C", 1)])
        #expect(list.apps.map(\.name) == ["A", "B", "C"])
    }
}

@MainActor
@Suite("Quitting apps", .timeLimit(.minutes(1)))
struct AppQuitterTests {
    /// Stands in for the running apps, so no real app is involved.
    @MainActor
    final class FakeApps {
        var open: [Int32: AppInstance] = [:]
        var closesOnQuit = true
        var closesOnForceQuit = true
        var quits: [Int32] = []
        var forceQuits: [Int32] = []

        func handle(_ pid: Int32) -> RunningAppHandle? {
            guard let instance = open[pid] else { return nil }
            return RunningAppHandle(
                instance: instance,
                quit: { self.quits.append(pid); if self.closesOnQuit { self.open[pid] = nil } },
                forceQuit: { self.forceQuits.append(pid); if self.closesOnForceQuit { self.open[pid] = nil } }
            )
        }
    }

    private let fake = FakeApps()
    private let instance = AppInstance(pid: 700_001, startTime: 5, bundleID: "com.example.foo")

    private func makeQuitter(resultLifetime: Duration = .seconds(30)) -> AppQuitter {
        AppQuitter(lookUp: { [fake] in fake.handle($0) }, patience: .milliseconds(40),
                   resultLifetime: resultLifetime, pollInterval: .milliseconds(5))
    }

    private func app(_ instances: [AppInstance], path: String = "/Applications/Foo.app", isProtected: Bool = false) -> AppResourceUsage {
        AppResourceUsage(bundlePath: path, name: "Foo", memoryBytes: 1, cpuPercent: 0, instances: instances, isProtected: isProtected)
    }

    @Test("A normal quit closes every copy, and opening the app again starts afresh")
    func quitsNormally() async {
        let second = AppInstance(pid: 700_002, startTime: 6, bundleID: "com.example.foo")
        fake.open = [instance.pid: instance, second.pid: second]
        let quitter = makeQuitter()
        let foo = app([instance, second])
        let task = quitter.quit(foo)
        #expect(quitter.phase(for: foo) == .quitting)
        #expect(quitter.quit(foo) == nil)
        await task?.value
        #expect(fake.quits == [instance.pid, second.pid])
        #expect(fake.forceQuits.isEmpty)
        // Not back to a plain Quit button before the list has caught up.
        #expect(quitter.phase(for: foo) == .closed)
        let reopened = AppInstance(pid: 700_009, startTime: 9, bundleID: "com.example.foo")
        #expect(quitter.phase(for: app([reopened])) == nil)
    }

    @Test("A refused quit offers force quit, which only happens once confirmed")
    func forceQuitsOnlyWhenConfirmed() async {
        fake.open = [instance.pid: instance]
        fake.closesOnQuit = false
        let quitter = makeQuitter()
        let foo = app([instance])
        quitter.requestForceQuit(foo)
        #expect(quitter.pendingForceQuit == nil)
        // Not without a normal quit first.
        #expect(quitter.confirmForceQuit(foo) == nil)

        await quitter.quit(foo)?.value
        #expect(quitter.phase(for: foo) == .stillOpen)

        quitter.requestForceQuit(foo)
        quitter.cancelForceQuit()
        #expect(quitter.pendingForceQuit == nil)
        #expect(quitter.phase(for: foo) == .stillOpen)
        #expect(fake.forceQuits.isEmpty)

        quitter.requestForceQuit(foo)
        #expect(quitter.pendingForceQuit == foo)
        await quitter.confirmForceQuit(foo)?.value
        #expect(quitter.pendingForceQuit == nil)
        #expect(fake.forceQuits == [instance.pid])
        #expect(quitter.phase(for: foo) == .closed)
        #expect(quitter.confirmForceQuit(foo) == nil)
    }

    @Test("Force quit works even if the dialog closes before its button acts")
    func confirmsAfterDialogClosed() async throws {
        fake.open = [instance.pid: instance]
        fake.closesOnQuit = false
        let quitter = makeQuitter()
        await quitter.quit(app([instance]))?.value
        quitter.requestForceQuit(app([instance]))
        let asked = try #require(quitter.pendingForceQuit)
        quitter.cancelForceQuit()
        await quitter.confirmForceQuit(asked)?.value
        #expect(fake.forceQuits == [instance.pid])
    }

    @Test("Withdraws the force quit question once the app has closed by itself")
    func withdrawsQuestion() async {
        fake.open = [instance.pid: instance]
        fake.closesOnQuit = false
        let quitter = makeQuitter()
        let foo = app([instance])
        await quitter.quit(foo)?.value
        quitter.requestForceQuit(foo)
        quitter.cancelForceQuitIfClosed(in: [foo])
        #expect(quitter.pendingForceQuit == foo)
        quitter.cancelForceQuitIfClosed(in: [])
        #expect(quitter.pendingForceQuit == nil)
    }

    @Test("Force quit leaves alone a copy that opened after the app was asked to quit")
    func forceQuitSparesNewCopy() async {
        let newCopy = AppInstance(pid: 700_002, startTime: 6, bundleID: "com.example.foo")
        fake.open = [instance.pid: instance]
        fake.closesOnQuit = false
        let quitter = makeQuitter()
        await quitter.quit(app([instance]))?.value
        fake.open[newCopy.pid] = newCopy
        quitter.requestForceQuit(app([instance, newCopy]))
        #expect(quitter.pendingForceQuit?.instances == [instance])
        await quitter.confirmForceQuit(app([instance, newCopy]))?.value
        #expect(fake.forceQuits == [instance.pid])
        #expect(fake.open[newCopy.pid] != nil)
    }

    @Test("Says so when even a force quit fails, then goes back to normal")
    func reportsFailure() async throws {
        fake.open = [instance.pid: instance]
        fake.closesOnQuit = false
        fake.closesOnForceQuit = false
        let quitter = makeQuitter(resultLifetime: .milliseconds(200))
        let foo = app([instance])
        await quitter.quit(foo)?.value
        quitter.requestForceQuit(foo)
        await quitter.confirmForceQuit(foo)?.value
        #expect(quitter.phase(for: foo) == .failed)
        while quitter.phase(for: foo) != nil { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test("Never touches a process that took over the PID", arguments: [
        AppInstance(pid: 700_001, startTime: 99, bundleID: "com.example.foo"),
        AppInstance(pid: 700_001, startTime: 5, bundleID: "com.example.other")
    ])
    func ignoresReusedPID(replacement: AppInstance) async {
        fake.open = [replacement.pid: replacement]
        let quitter = makeQuitter()
        await quitter.quit(app([instance]))?.value
        #expect(fake.quits.isEmpty)

        // Also when the PID changes hands while the force quit dialog is open.
        fake.open = [instance.pid: instance]
        fake.closesOnQuit = false
        await quitter.quit(app([instance]))?.value
        quitter.requestForceQuit(app([instance]))
        fake.open = [replacement.pid: replacement]
        await quitter.confirmForceQuit(app([instance]))?.value
        #expect(fake.forceQuits.isEmpty)
        #expect(quitter.phase(for: app([replacement])) == nil)
    }

    @Test("Refuses protected and closed apps, even when a protected one isn't marked")
    func refusesProtected() async {
        let finder = AppInstance(pid: 700_003, startTime: 1, bundleID: "com.apple.finder")
        fake.open = [instance.pid: instance, finder.pid: finder]
        let quitter = makeQuitter()
        #expect(quitter.quit(app([instance], isProtected: true)) == nil)
        #expect(quitter.quit(app([])) == nil)
        await quitter.quit(app([finder], path: "/System/Library/CoreServices/Finder.app"))?.value
        #expect(fake.quits.isEmpty)
    }
}
