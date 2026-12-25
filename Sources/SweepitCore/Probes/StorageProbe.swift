import Foundation

/// Injectable filesystem & clock environment so probes can be tested purely against temp fixtures.
public struct ProbeEnvironment: Sendable {
    public let homeDirectory: String
    public let systemRoot: String
    /// The current time, except during a scan and in tests, where it stands still.
    public var now: Date { fixedNow ?? Date() }
    public let minimumReportedBytes: Int64
    /// macOS's per-user cache folder under `/var/folders`. `nil` skips it.
    public let userCacheDirectory: String?
    public let localSnapshotLister: @Sendable () -> [String]
    private var fixedNow: Date?
    /// Set by `ScanEngine` for the length of one scan.
    private var scanCache: ScanCache?

    public init(
        homeDirectory: String,
        systemRoot: String = "/",
        now: Date = Date(),
        minimumReportedBytes: Int64 = 1_000_000,
        userCacheDirectory: String? = nil,
        localSnapshotLister: @escaping @Sendable () -> [String] = ProbeEnvironment.defaultLocalSnapshotLister
    ) {
        self.homeDirectory = (homeDirectory as NSString).standardizingPath
        self.systemRoot = (systemRoot as NSString).standardizingPath
        self.fixedNow = now
        self.minimumReportedBytes = max(1, minimumReportedBytes)
        self.userCacheDirectory = userCacheDirectory
        self.localSnapshotLister = localSnapshotLister
    }

    /// This environment with a new, empty cache for work that several probes of one scan need.
    func startingScan() -> ProbeEnvironment {
        var copy = self
        copy.scanCache = ScanCache()
        copy.fixedNow = now
        return copy
    }

    /// The installed apps, read once per scan. Outside a scan they are read again on every call.
    func appResolver() async -> AppSupportAppResolver {
        guard let scanCache else { return AppSupportAppResolver(environment: self) }
        return await scanCache.appResolver.value { AppSupportAppResolver(environment: self) }
    }

    /// Cache folders in `~/Library/Application Support`, walked once per scan for both tiers. Unreadable folders are
    /// reported to the `walker` of the probe that asks first.
    func appSupportDirectories(
        tier: AppSupportCacheRules.Tier,
        walker: DirectoryWalker = DirectoryWalker()
    ) async throws -> [AppSupportCacheRules.MatchedDirectory] {
        guard let scanCache else {
            return try AppSupportCacheRules.findMatchedDirectories(in: self, walker: walker).filter { $0.tier == tier }
        }
        return try await scanCache.appSupportDirectories
            .value { try AppSupportCacheRules.findMatchedDirectories(in: self, walker: walker) }
            .filter { $0.tier == tier }
    }

    public static func live() -> ProbeEnvironment {
        var environment = ProbeEnvironment(
            homeDirectory: NSHomeDirectory(),
            systemRoot: "/",
            userCacheDirectory: darwinUserCacheDirectory()
        )
        // The app can stay open for weeks.
        environment.fixedNow = nil
        return environment
    }

    private static func darwinUserCacheDirectory() -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count) > 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    public func homePath(_ relative: String) -> String {
        let trimmed = relative.hasPrefix("/") ? String(relative.dropFirst()) : relative
        return ((homeDirectory as NSString).appendingPathComponent(trimmed) as NSString).standardizingPath
    }

    public func systemPath(_ relative: String) -> String {
        let trimmed = relative.hasPrefix("/") ? String(relative.dropFirst()) : relative
        if systemRoot == "/" {
            return ("/" + trimmed as NSString).standardizingPath
        }
        return ((systemRoot as NSString).appendingPathComponent(trimmed) as NSString).standardizingPath
    }

    /// Reads APFS local Time Machine snapshot names via `/usr/bin/tmutil` (read-only).
    public static func defaultLocalSnapshotLister() -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
        process.arguments = ["listlocalsnapshots", "/"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return [] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let text = String(data: data, encoding: .utf8) else { return [] }
            return text
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.hasPrefix("com.apple.TimeMachine.") }
        } catch {
            return []
        }
    }
}

/// Results shared by the probes of one scan.
private struct ScanCache: Sendable {
    let appResolver = SharedResult<AppSupportAppResolver>()
    let appSupportDirectories = SharedResult<[AppSupportCacheRules.MatchedDirectory]>()
}

/// Computes a value on first use; callers that arrive meanwhile wait for it. A failure is not kept.
private actor SharedResult<Value: Sendable> {
    private var stored: Value?

    func value(_ compute: @Sendable () throws -> Value) rethrows -> Value {
        if let stored { return stored }
        let value = try compute()
        stored = value
        return value
    }
}

/// A single self-contained storage probe that inspects one macOS source.
public protocol StorageProbe: Sendable {
    var id: String { get }
    func run(walker: DirectoryWalker, environment: ProbeEnvironment) async throws -> [ScanItem]
}

/// Formats idle age concisely for row subtitles, e.g. `"idle 3d"` or `"active today"`.
enum IdleAgeFormatter {
    static func suffix(lastModified: Date?, now: Date) -> String? {
        guard let lastModified else { return nil }
        let seconds = max(0, now.timeIntervalSince(lastModified))
        let days = Int(seconds / 86_400)
        if days == 0 { return "active today" }
        if days == 1 { return "idle 1d" }
        if days < 30 { return "idle \(days)d" }
        let months = max(1, days / 30)
        return "idle \(months) mo"
    }
}
