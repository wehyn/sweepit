import Foundation

/// One running copy of an app. The start time tells it apart from a later process that got the same PID.
public struct AppInstance: Hashable, Sendable {
    public let pid: Int32
    public let startTime: UInt64
    public let bundleID: String?

    public init(pid: Int32, startTime: UInt64, bundleID: String?) {
        self.pid = pid
        self.startTime = startTime
        self.bundleID = bundleID
    }
}

/// What one app uses, including its helper processes.
public struct AppResourceUsage: Identifiable, Equatable, Sendable {
    public var id: String { bundlePath }

    public let bundlePath: String
    public let name: String
    public let memoryBytes: Int64
    /// May exceed 100% on multi-core Macs.
    public let cpuPercent: Double
    /// Running copies of the app itself, without helpers. Empty once the app has closed.
    public let instances: [AppInstance]
    /// Sweepit itself and parts of macOS, which must not be quit from here.
    public let isProtected: Bool

    public init(
        bundlePath: String,
        name: String,
        memoryBytes: Int64,
        cpuPercent: Double,
        instances: [AppInstance],
        isProtected: Bool
    ) {
        self.bundlePath = bundlePath
        self.name = name
        self.memoryBytes = memoryBytes
        self.cpuPercent = cpuPercent
        self.instances = instances
        self.isProtected = isProtected
    }

    public var isClosed: Bool { instances.isEmpty }
    public var canQuit: Bool { !isProtected && !isClosed }

    func limited(to copies: Set<AppInstance>) -> AppResourceUsage {
        AppResourceUsage(bundlePath: bundlePath, name: name, memoryBytes: memoryBytes, cpuPercent: cpuPercent,
                         instances: instances.filter(copies.contains), isProtected: isProtected)
    }

    func closed() -> AppResourceUsage {
        AppResourceUsage(bundlePath: bundlePath, name: name, memoryBytes: 0, cpuPercent: 0, instances: [], isProtected: isProtected)
    }
}

public struct AppUsageSnapshot: Equatable, Sendable {
    public let apps: [AppResourceUsage]
    /// Everything readable that belongs to no app: command-line tools, daemons and parts of macOS.
    public let otherMemoryBytes: Int64
    public let otherCPUPercent: Double

    public init(apps: [AppResourceUsage], otherMemoryBytes: Int64, otherCPUPercent: Double) {
        self.apps = apps
        self.otherMemoryBytes = otherMemoryBytes
        self.otherCPUPercent = otherCPUPercent
    }
}

/// One process as read from the system.
public struct ProcessReading: Equatable, Sendable {
    public let pid: Int32
    public let startTime: UInt64
    /// Nil when the file is gone, for example after an update replaced an open app.
    public let executablePath: String?
    public let memoryBytes: Int64
    public let cpuNanoseconds: UInt64

    public init(pid: Int32, startTime: UInt64, executablePath: String?, memoryBytes: Int64, cpuNanoseconds: UInt64) {
        self.pid = pid
        self.startTime = startTime
        self.executablePath = executablePath
        self.memoryBytes = memoryBytes
        self.cpuNanoseconds = cpuNanoseconds
    }
}

/// An app macOS reports as running.
public struct RunningApp: Equatable, Sendable {
    public let pid: Int32
    public let bundleID: String?
    public let name: String?
    public let bundlePath: String?
    /// Has a Dock icon, unlike menu bar apps and background agents.
    public let isRegular: Bool

    public init(pid: Int32, bundleID: String?, name: String?, bundlePath: String?, isRegular: Bool) {
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
        self.bundlePath = bundlePath
        self.isRegular = isRegular
    }
}

/// Apps that must never be quit from Sweepit.
public enum AppProtection {
    private static let bundleIDs: Set<String> = [
        "com.wehyn.sweepit",
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.loginwindow",
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.windowmanager",
        "com.apple.spotlight"
    ]

    public static func isProtected(pid: Int32, bundleID: String?, bundlePath: String) -> Bool {
        pid == ProcessInfo.processInfo.processIdentifier
            || bundleID.map { bundleIDs.contains($0.lowercased()) } == true
            || isPartOfMacOS(bundlePath)
    }

    /// Apps that come with macOS, such as Notes and Safari, are ordinary apps in `/System/Applications`
    /// (Safari's is on its own system volume). Everything else in `/System` is macOS itself.
    static func isPartOfMacOS(_ path: String) -> Bool {
        // The full path of the user's own files, which macOS normally shortens.
        let dataVolume = "/System/Volumes/Data/"
        if path.hasPrefix(dataVolume) { return isPartOfMacOS("/" + path.dropFirst(dataVolume.count)) }
        if path.hasPrefix("/System/") { return !path.contains("/System/Applications/") }
        return ["/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
    }
}

public enum AppUsageGrouping {
    /// Apps inside Xcode that people know as apps of their own: Simulator, and Device Hub, which runs
    /// the simulators from Xcode 27 on.
    private static let separateBundleIDs: Set<String> = ["com.apple.iphonesimulator", "com.apple.dt.devices"]

    /// Adds up processes per app. A process belongs to the outermost running app whose bundle contains
    /// its executable, except that Simulator is kept apart from Xcode. The app has to be running: command-line tools inside Xcode, for example, are not
    /// Xcode being open. Helpers outside the bundle, such as Safari's web pages, count as other
    /// processes, because macOS has no public way to tell which app they work for.
    public static func snapshot(
        processes: [ProcessReading],
        runningApps: [RunningApp],
        cpuPercent: (ProcessReading) -> Double
    ) -> AppUsageSnapshot {
        let processByPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var appsByRoot: [String: [RunningApp]] = [:]
        var rootByPID: [Int32: String] = [:]
        var separateRoots: Set<String> = []
        for app in runningApps {
            guard let process = processByPID[app.pid],
                  let root = bundleRoot(of: app, executablePath: process.executablePath),
                  // Finder is worth showing; the many background agents of macOS are not.
                  app.isRegular || !AppProtection.isPartOfMacOS(root)
            else { continue }
            appsByRoot[root, default: []].append(app)
            rootByPID[app.pid] = root
            if let id = app.bundleID, separateBundleIDs.contains(id.lowercased()) { separateRoots.insert(root) }
        }

        var usage: [String: (memory: Int64, cpu: Double)] = [:]
        var otherMemory: Int64 = 0
        var otherCPU = 0.0
        for process in processes {
            let cpu = cpuPercent(process)
            let folders = ancestors(of: process.executablePath ?? rootByPID[process.pid].map { $0 + "/" } ?? "")
            let owner = folders.first(where: separateRoots.contains)
                ?? folders.first { appsByRoot[$0] != nil }
                ?? rootByPID[process.pid]
            if let owner {
                usage[owner, default: (0, 0)].memory += process.memoryBytes
                usage[owner, default: (0, 0)].cpu += cpu
            } else {
                otherMemory += process.memoryBytes
                otherCPU += cpu
            }
        }

        let apps = usage.compactMap { root, used -> AppResourceUsage? in
            guard let running = appsByRoot[root]?.sorted(by: { $0.pid < $1.pid }) else { return nil }
            // Next to an app with a Dock icon, the ones without are its helpers.
            let copies = running.contains(where: \.isRegular) ? running.filter(\.isRegular) : running
            return AppResourceUsage(
                bundlePath: root,
                name: copies.lazy.compactMap(\.name).first { !$0.isEmpty }
                    ?? ((root as NSString).lastPathComponent as NSString).deletingPathExtension,
                memoryBytes: used.memory,
                cpuPercent: used.cpu,
                instances: copies.compactMap { copy in
                    processByPID[copy.pid].map { AppInstance(pid: copy.pid, startTime: $0.startTime, bundleID: copy.bundleID) }
                },
                isProtected: copies.contains {
                    AppProtection.isProtected(pid: $0.pid, bundleID: $0.bundleID, bundlePath: root)
                }
            )
        }
        return AppUsageSnapshot(apps: apps, otherMemoryBytes: otherMemory, otherCPUPercent: otherCPU)
    }

    /// The app's own bundle: the innermost `.app` around its executable. The path of the process comes first
    /// because macOS may report the bundle under another spelling. Extensions, services and helpers inside
    /// an app report a bundle of their own; they can run while the app is closed, so they don't count.
    private static func bundleRoot(of app: RunningApp, executablePath: String?) -> String? {
        guard let bundlePath = app.bundlePath, bundlePath.hasSuffix(".app") else { return nil }
        return ancestors(of: executablePath ?? "").last { $0.hasSuffix(".app") } ?? bundlePath
    }

    /// Folders containing `path`, outermost first.
    private static func ancestors(of path: String) -> [String] {
        path.indices.dropFirst().filter { path[$0] == "/" }.map { String(path[..<$0]) }
    }
}

/// Keeps rows in place while their numbers change, so the row under the pointer stays the same app.
public struct SteadyAppList: Sendable {
    public private(set) var apps: [AppResourceUsage] = []

    public init() {}

    /// A row only moves above another once it is ahead by `margin` (0.15 is 15%). While `isHeld`,
    /// nothing moves: apps that closed stay as closed rows and new ones go to the end.
    public mutating func update(
        _ latest: [AppResourceUsage],
        margin: Double,
        isHeld: Bool = false,
        by value: (AppResourceUsage) -> Double
    ) {
        var remaining = Dictionary(latest.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var rows = apps.compactMap { row in remaining.removeValue(forKey: row.id) ?? (isHeld ? row.closed() : nil) }
        let added = remaining.values.sorted { (value($0), $1.id) > (value($1), $0.id) }
        if isHeld {
            apps = rows + added
            return
        }
        for app in added {
            rows.insert(app, at: rows.firstIndex { value($0) < value(app) } ?? rows.count)
        }
        for index in rows.indices {
            // Compared with every row above, or a chain of small gaps could keep the largest app at the bottom.
            let app = rows[index]
            if let position = rows[..<index].firstIndex(where: { value(app) > value($0) * (1 + margin) }) {
                rows.remove(at: index)
                rows.insert(app, at: position)
            }
        }
        apps = rows
    }
}
