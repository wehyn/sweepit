#if DEBUG
import AppKit
import SweepitCore
import SwiftUI
import Synchronization

/// Debug builds only. `SWEEPIT_DEMO=1` runs the app on a throwaway home folder in the temporary
/// directory, with its own settings and logs, so screens can be tried without touching real files.
///
/// With `SWEEPIT_SHOT=/path.png` it shows the panel in a plain window, saves a screenshot and quits.
/// Optional: `SWEEPIT_PAGE` (home, safeOnly, addReview, safe, review, manual, item, applications,
/// diskMap, activity, macStatus, quitting, settings, confirm, confirmTrash, cleaning, cleaned, failed,
/// stopped, uninstall, noaccess, accessLost, unfinished, empty, emptyUnfinished), `SWEEPIT_ITEM` (item ID for the item page), `SWEEPIT_TRASH_OFF=1`
/// (turns off Move Review items to the Trash), `SWEEPIT_DARK=1`, `SWEEPIT_BACKDROP` (wallpaper, white, black, busy), `SWEEPIT_SCROLL` (points).
@MainActor
enum DemoMode {
    private nonisolated static let env = ProcessInfo.processInfo.environment
    static var isOn: Bool { env["SWEEPIT_DEMO"] != nil || env["SWEEPIT_SHOT"] != nil }

    static func makeModel() -> AppModel {
        let page = env["SWEEPIT_PAGE"] ?? "home"
        let isEmpty = page.hasPrefix("empty")
        let root = NSTemporaryDirectory() + "sweepit-demo-\(ProcessInfo.processInfo.processIdentifier)"
        let home = root + "/home"
        // Beside the home folder, because nothing inside it is ever removed as administrator.
        let system = root + "/system"
        if !isEmpty { writeFixtures(home: home, system: system) }
        if page.lowercased().hasSuffix("unfinished") {
            // A Trash that can't be read makes one check fail.
            try? FileManager.default.createDirectory(atPath: home + "/.Trash", withIntermediateDirectories: true)
            chmod(home + "/.Trash", 0)
        }
        let environment = ProbeEnvironment(
            homeDirectory: home,
            systemRoot: system,
            minimumReportedBytes: 1,
            localSnapshotLister: { [] }
        )
        let support = URL(fileURLWithPath: home + "/support")
        let log = OperationLogStore(fileURL: support.appendingPathComponent("operations.jsonl"))
        let settings = AppSettingsStore(defaults: UserDefaults(suiteName: "sweepit.demo")!)
        // Dismissed before access was given: losing it later must still show the notice.
        settings.dismissedFDABanner = page == "accessLost"
        if page == "accessLost" { chmod(home + "/locked", 0o700) }
        // Real apps must never be listed here, because their Quit buttons would work.
        let apps = DemoApps()
        let model = AppModel(
            settings: settings,
            fdaChecker: FullDiskAccessChecker(probePaths: [home + (["noaccess", "accessLost"].contains(page) ? "/locked" : "")]),
            loginController: DemoLoginController(),
            scanEngine: ScanEngine(probes: BuiltInProbes.all(), environment: environment),
            operationLogStore: log,
            appInventoryScanner: AppInventoryScanner(
                environment: environment,
                selfBundlePath: nil,
                lastUsedProvider: { path in Date().addingTimeInterval(path.contains("Old") ? -86_400 * 300 : -86_400 * 2) },
                signingInfoProvider: { _ in nil }
            ),
            runningBundleIDsProvider: { ["com.google.Chrome"] },
            runningAppNamesProvider: { ["Google Chrome"] },
            reclaimEngine: ReclaimEngine(
                environment: environment,
                operationLog: log,
                runningBundleIDsProvider: { ["com.google.Chrome"] },
                runningAppNamesProvider: { ["Google Chrome"] },
                trashHandler: { url in
                    Thread.sleep(forTimeInterval: env["SWEEPIT_PAGE"] == "cleaning" ? 3 : 0.2)
                    if env["SWEEPIT_PAGE"] == "failed", url.pathExtension == "pkg" { throw CocoaError(.fileWriteNoPermission) }
                    let target = URL(fileURLWithPath: home + "/trashed-" + UUID().uuidString)
                    try FileManager.default.moveItem(at: url, to: target)
                    return target
                },
                adminRemover: { _ in .cancelled }
            ),
            historyStore: HistoryStore(fileURL: support.appendingPathComponent("history.json")),
            appUsageMonitor: AppUsageMonitor(readProcesses: { apps.processes() }, readRunningApps: { apps.running() }),
            appQuitter: AppQuitter(lookUp: { apps.handle(pid: $0) }, patience: .seconds(3))
        )
        // Not through `settings`, which demo runs at the same time share.
        model.trashReviewItems = env["SWEEPIT_TRASH_OFF"] == nil
        model.diskMapRootPath = DiskTreeNode.standardizedPath(home)
        model.diskMapDrillStack = [model.diskMapRootPath]
        return model
    }

    private static func writeFixtures(home: String, system: String) {
        func file(_ path: String, _ megabytes: Int, in root: String? = nil) {
            let url = URL(fileURLWithPath: (root ?? home) + "/" + path)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(repeating: 7, count: megabytes * 1_000_000).write(to: url)
        }
        file("Library/Developer/Xcode/DerivedData/Sweepit-abc/Build/a.o", 13)
        file("Library/Caches/Homebrew/downloads/node.tar.gz", 6)
        file(".npm/_cacache/content/x", 12)
        file("Library/Caches/com.google.Chrome/Default/Cache/data", 16)
        file("Library/Caches/com.spotify.client/Data/blob", 9)
        file("Library/Caches/com.hnc.Discord/Cache/blob", 7)
        for index in 1...14 { file("Library/Caches/com.example.tool\(index)/blob", 1) }
        file("Library/Logs/Old/app.log", 3)
        file("Library/Developer/Xcode/iOS DeviceSupport/iPhone 27.0/Symbols/lib", 22)
        file("Library/Developer/Xcode/Archives/2025/Old.xcarchive/data", 8)
        // Shown under Manual.
        file("Library/Application Support/com.abueammar.tinycast/images/a.png", 6)
        file(".Trash/old-video.mov", 11)
        file("Downloads/Installer-with-a-really-long-name-that-has-to-be-shortened.dmg", 14)
        file("Downloads/Tool.pkg", 5)
        file("Documents/Projects/site/node_modules/pkg/index.js", 9)
        file("Projects/shop/package.json", 0)
        file("Projects/shop/node_modules/pkg/index.js", 8)
        file("Projects/shop/dist/app.js", 2)
        file("Projects/mobile/Podfile", 0)
        file("Projects/mobile/Pods/Library/lib.a", 6)
        file("Library/pnpm/store/v10/files/blob", 7)
        file("Library/Caches/ms-playwright/chromium/chrome", 12)
        file("Library/Developer/CoreSimulator/Devices/A1/data/app", 10)
        file("Library/Developer/CoreSimulator/Images/iOS-27.dmg", 24, in: system)
        file("Library/Application Support/Firefox/Profiles/a.default/storage/default/https+++example.com/cache/blob", 4)
        for version in ["v20.1.0", "v22.1.0", "v24.1.0"] { file(".nvm/versions/node/\(version)/bin/node", 5) }
        file(".nvm/alias/default", 0)
        try? Data("v24.1.0".utf8).write(to: URL(fileURLWithPath: home + "/.nvm/alias/default"))
        file("Movies/holiday.mov", 26)
        for (name, id, size) in [("Pixel Studio", "com.example.pixel", 18), ("Old Notes", "com.example.oldnotes", 9),
                                 ("Google Chrome", "com.google.Chrome", 14), ("Old Game Launcher", "com.example.oldgame", 21)] {
            let app = "Applications/\(name).app/Contents"
            file("\(app)/MacOS/\(name)", size)
            let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundleExecutable": name,
                                        "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "2.1"]
            try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: URL(fileURLWithPath: "\(home)/\(app)/Info.plist"))
            file("Library/Caches/\(id)/blob", 2)
            file("Library/Application Support/\(id)/data", 3)
        }
        let old = Date().addingTimeInterval(-86_400 * 120)
        for path in ["Projects/shop/package.json", "Projects/mobile/Podfile", "Library/Logs/Old/app.log", "Downloads/Tool.pkg", "Downloads/Installer-with-a-really-long-name-that-has-to-be-shortened.dmg"] {
            try? FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: home + "/" + path)
        }
        try? FileManager.default.createDirectory(atPath: home + "/locked", withIntermediateDirectories: true, attributes: [.posixPermissions: 0])
    }

    // MARK: - Screenshot window

    private static var window: NSWindow?

    static func startScreenshotIfRequested(model: AppModel) {
        guard let output = env["SWEEPIT_SHOT"] else { return }
        let dark = env["SWEEPIT_DARK"] != nil
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = CGSize(width: SweepitTokens.panelWidth + 60, height: SweepitTokens.panelHeight + 60)
        let root = ZStack {
            DemoBackdrop(name: env["SWEEPIT_BACKDROP"] ?? "wallpaper", dark: dark)
            PanelRootView(model: model).modifier(DemoWindowGlass())
        }
        .frame(width: size.width, height: size.height)
        .environment(\.controlActiveState, .key)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 80, y: 80), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: root)
        // Behind every other window, so test runs don't interrupt whoever is using the Mac.
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        self.window = window

        Task {
            await settle(model, page: env["SWEEPIT_PAGE"] ?? "home")
            // The page has to be on screen before it can scroll.
            try? await Task.sleep(for: .milliseconds(400))
            if let points = env["SWEEPIT_SCROLL"].flatMap(Double.init), let view = (window.attachedSheet ?? window).contentView {
                let scrollView = scrollViews(in: view).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
                scrollView?.documentView?.scroll(CGPoint(x: 0, y: points))
            }
            try? await Task.sleep(for: .milliseconds(700))
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l\((window.attachedSheet ?? window).windowNumber)", output]
            try? capture.run()
            capture.waitUntilExit()
            removeFixtures()
            // `terminate` waits for an open sheet.
            exit(0)
        }
    }

    /// Removes this run's fake home and any left by demo runs that were killed.
    static func removeFixtures() {
        let prefix = "sweepit-demo-"
        let root = NSTemporaryDirectory()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [] where name.hasPrefix(prefix) {
            guard let pid = pid_t(name.dropFirst(prefix.count)) else { continue }
            let isOwn = pid == ProcessInfo.processInfo.processIdentifier
            guard isOwn || (kill(pid, 0) != 0 && errno == ESRCH) else { continue }
            // Unreadable folders must be readable again or removal fails part-way.
            for folder in ["locked", ".Trash"] {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root + name + "/home/" + folder)
            }
            try? FileManager.default.removeItem(atPath: root + name)
        }
    }

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
    }

    private static func wait(_ condition: () -> Bool) async {
        for _ in 0..<150 where !condition() { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private static func settle(_ model: AppModel, page: String) async {
        await wait { model.lastScannedAt != nil && !model.isScanning }
        switch page {
        case "safeOnly":
            model.applyPreset(.addReview)
            if let trash = model.scanSnapshot.items.first(where: \.isTrash) { model.toggleSelection(for: trash) }
            model.applyPreset(.safeOnly)
        case "addReview":
            model.applyPreset(.addReview)
            model.open(.tier(.review))
        case "safe": model.open(.tier(.safe))
        case "review": model.open(.tier(.review))
        case "manual": model.open(.tier(.manual))
        case "item":
            if let id = env["SWEEPIT_ITEM"] {
                model.open(.item(id))
                return
            }
            model.open(.tier(.safe))
            if let item = model.scanSnapshot.items(for: .safe).max(by: { $0.children.count < $1.children.count }) { model.open(.item(item.id)) }
        case "applications", "uninstall":
            model.open(.applications)
            await wait { model.apps.snapshot != nil && !model.apps.isScanning }
            if page == "uninstall", let app = model.apps.snapshot?.apps.first(where: { $0.displayName.contains("Old") }) {
                model.requestAppAction(.uninstall, for: app)
            }
        case "diskMap":
            model.open(.diskMap)
            await wait { model.diskMapSnapshot != nil && !model.isScanningDiskMap }
        case "activity", "cleaned", "failed", "cleaning", "stopped", "confirm", "confirmTrash":
            model.applyPreset(.addReview)
            if page == "confirmTrash", let trash = model.scanSnapshot.items.first(where: \.isTrash) {
                model.toggleSelection(for: trash)
            }
            model.openCleanConfirmation()
            await wait { model.cleanPlan != nil }
            guard !page.hasPrefix("confirm"), let plan = model.cleanPlan else { return }
            model.executeClean(plan)
            if page == "stopped" { await wait { (model.cleanProgress?.completedTargets ?? 0) > 8 } }
            if page == "cleaning" { await wait { model.cleanProgress?.currentItemTitle.hasPrefix("Installer") == true } }
            if page == "cleaning" { return }
            if page == "stopped" { model.stopCleaning() }
            await wait { !model.isCleaning && !model.isScanning }
            if page == "activity" { model.open(.activity) }
        case "macStatus":
            model.open(.macStatus)
            await wait { model.cpuHistory.count > 3 }
        case "quitting":
            model.open(.macStatus)
            await wait { !model.appUsage.byMemory.apps.isEmpty }
            let quitter = model.appUsage.quitter
            for app in model.appUsage.byMemory.apps where app.name == "Notes" { quitter.quit(app) }
            await wait { model.appUsage.byMemory.apps.contains { quitter.phase(for: $0) == .stillOpen } }
            for app in model.appUsage.byMemory.apps where app.name == "Maps" { quitter.quit(app) }
        case "settings": model.open(.settings)
        case "accessLost":
            chmod(NSTemporaryDirectory() + "sweepit-demo-\(ProcessInfo.processInfo.processIdentifier)/home/locked", 0)
            model.refreshFDAStatus()
        default: break
        }
    }
}

/// Made-up running apps, drawn with icons every Mac has. Quitting one only removes it from this list;
/// Notes acts as if it asks about unsaved work and has to be force quit.
private final class DemoApps: Sendable {
    private static let firstPID: Int32 = 900_000
    private static let apps: [(name: String, path: String, megabytes: Int64, load: Double)] = [
        ("Mail", "/System/Applications/Mail.app", 1_840, 0.31),
        ("Maps", "/System/Applications/Maps.app", 1_210, 0.06),
        ("Notes", "/System/Applications/Notes.app", 640, 0.02),
        ("Finder", "/System/Library/CoreServices/Finder.app", 410, 0.01),
        ("Music", "/System/Applications/Music.app", 385, 0.12),
        ("Calendar", "/System/Applications/Calendar.app", 220, 0),
        ("An app with a really long name that has to be shortened", "/System/Applications/Chess.app", 160, 1.4)
    ]
    private let closed = Mutex<Set<Int32>>([])

    func running() -> [RunningApp] {
        let closed = closed.withLock { $0 }
        return Self.apps.enumerated().compactMap { index, app in
            let pid = Self.firstPID + Int32(index)
            guard !closed.contains(pid) else { return nil }
            return RunningApp(pid: pid, bundleID: "com.example.demo\(index)", name: app.name, bundlePath: app.path, isRegular: true)
        }
    }

    func processes() -> [ProcessReading] {
        let now = Double(DispatchTime.now().uptimeNanoseconds)
        let apps = running().map { app in
            let details = Self.apps[Int(app.pid - Self.firstPID)]
            let wobble = Int64.random(in: -8...8)
            return ProcessReading(pid: app.pid, startTime: 1, executablePath: details.path + "/Contents/MacOS/app",
                                  memoryBytes: (details.megabytes + wobble) * 1_048_576, cpuNanoseconds: UInt64(now * details.load))
        }
        return apps + [ProcessReading(pid: 899_999, startTime: 1, executablePath: "/usr/local/bin/tool",
                                      memoryBytes: 2_300 * 1_048_576, cpuNanoseconds: UInt64(now * 0.2))]
    }

    @MainActor
    func handle(pid: Int32) -> RunningAppHandle? {
        guard let app = running().first(where: { $0.pid == pid }) else { return nil }
        let close: @Sendable () -> Void = { self.closed.withLock { _ = $0.insert(pid) } }
        return RunningAppHandle(
            instance: AppInstance(pid: pid, startTime: 1, bundleID: app.bundleID),
            quit: { if app.name != "Notes" { DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: close) } },
            forceQuit: close
        )
    }
}

private struct DemoLoginController: LaunchAtLoginControlling {
    func currentState() -> LaunchAtLoginState { .disabled }
    func setEnabled(_ enabled: Bool) throws {}
}

/// Stand-in for the glass of the real menu bar window.
private struct DemoWindowGlass: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        if #available(macOS 26.0, *) {
            content.clipShape(shape).glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial).clipShape(shape)
        }
    }
}

/// Stand-in for whatever is behind the panel.
private struct DemoBackdrop: View {
    let name: String
    let dark: Bool

    var body: some View {
        switch name {
        case "white": Color.white
        case "black": Color.black
        case "busy":
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
                for row in 0..<60 {
                    context.draw(Text("The quick brown fox jumps over the lazy dog again and again and again").font(.system(size: 13)).foregroundStyle(.black),
                                 at: CGPoint(x: size.width / 2, y: CGFloat(row) * 14))
                }
            }
        default:
            ZStack {
                dark ? Color(red: 0.06, green: 0.10, blue: 0.26) : Color(red: 0.80, green: 0.89, blue: 1.0)
                Circle().fill(Color(red: 0.36, green: 0.30, blue: 0.85)).frame(width: 420).offset(x: 140, y: 40)
                Circle().fill(Color(red: 1.0, green: 0.55, blue: 0.35)).frame(width: 360).offset(x: -120, y: 330)
            }
            .clipped()
        }
    }
}
#endif
