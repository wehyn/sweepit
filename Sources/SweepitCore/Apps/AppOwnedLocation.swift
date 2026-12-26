import Foundation

/// Which of the App / Data / Caches buckets a folder counts towards.
public enum AppStorageKind: String, Sendable, Codable, CaseIterable {
    case app
    case data
    case caches

    public var title: String {
        switch self {
        case .app: "App"
        case .data: "Data"
        case .caches: "Caches"
        }
    }
}

/// A place where an installed app keeps its bundle or its per-user files.
public enum AppLocationKind: String, Sendable, Codable, CaseIterable {
    case bundle
    case applicationSupport
    case container
    case containerCaches
    case groupContainer
    case preferences
    case savedState
    case httpStorage
    case webKit
    case logs
    case caches
    case launchAgent

    public var storageKind: AppStorageKind {
        switch self {
        case .bundle: .app
        case .caches, .containerCaches: .caches
        default: .data
        }
    }

    public var title: String {
        switch self {
        case .bundle: "App bundle"
        case .applicationSupport: "Application Support"
        case .container: "Container"
        case .containerCaches: "Container caches"
        case .groupContainer: "Group Container"
        case .preferences: "Preferences"
        case .savedState: "Saved Application State"
        case .httpStorage: "HTTPStorages"
        case .webKit: "WebKit"
        case .logs: "Logs"
        case .caches: "Caches"
        case .launchAgent: "LaunchAgent"
        }
    }
}

/// The only filesystem locations Sweepit treats as app-owned. Shared by the inventory scanner
/// (to find leftovers) and by `PathValidator.forAppOwnedTargets` (to refuse anything else).
public enum AppOwnedLocation {
    struct LibraryRoot: Sendable {
        let kind: AppLocationKind
        let path: String
        /// Lowercased extension the entry must have, if any.
        let requiredExtension: String?
        /// The entry must be this type (nil = file or directory).
        let entryKind: FileEntryKind?
    }

    /// Folders that hold app bundles directly. Subfolders of these are never searched.
    public static func bundleParents(_ environment: ProbeEnvironment) -> [String] {
        [
            environment.systemPath("Applications"),
            environment.systemPath("Applications/Utilities"),
            environment.homePath("Applications")
        ]
    }

    static func libraryRoots(_ environment: ProbeEnvironment) -> [LibraryRoot] {
        func root(_ kind: AppLocationKind, _ relative: String, ext: String? = nil, entry: FileEntryKind? = nil) -> LibraryRoot {
            LibraryRoot(kind: kind, path: environment.homePath(relative), requiredExtension: ext, entryKind: entry)
        }
        return [
            root(.applicationSupport, "Library/Application Support", entry: .directory),
            root(.container, "Library/Containers", entry: .directory),
            root(.groupContainer, "Library/Group Containers", entry: .directory),
            root(.preferences, "Library/Preferences", ext: "plist", entry: .file),
            root(.savedState, "Library/Saved Application State", ext: "savedstate", entry: .directory),
            root(.httpStorage, "Library/HTTPStorages"),
            root(.webKit, "Library/WebKit", entry: .directory),
            root(.logs, "Library/Logs"),
            root(.caches, "Library/Caches"),
            root(.launchAgent, "Library/LaunchAgents", ext: "plist", entry: .file)
        ]
    }

    /// Relative path of a sandboxed app's caches inside its container.
    static let containerCachesRelative = "Data/Library/Caches"

    /// Classifies `path` as an app-owned location, or returns nil when it is anything else
    /// (including the parent folders themselves, nested paths, and hidden entries).
    public static func classify(_ path: String, environment: ProbeEnvironment) -> AppLocationKind? {
        let normalized = PathValidator.normalize(path)
        let parent = (normalized as NSString).deletingLastPathComponent
        let name = (normalized as NSString).lastPathComponent
        guard !name.isEmpty, !name.hasPrefix(".") else { return nil }

        if bundleParents(environment).contains(parent) {
            let isApp = (name as NSString).pathExtension.lowercased() == "app" && name.count > 4
            return isApp ? .bundle : nil
        }

        // ~/Library/Containers/<id>/Data/Library/Caches
        let containersRoot = environment.homePath("Library/Containers")
        let containerSuffix = "/" + containerCachesRelative
        if normalized.hasSuffix(containerSuffix) {
            let containerPath = String(normalized.dropLast(containerSuffix.count))
            let containerParent = (containerPath as NSString).deletingLastPathComponent
            let containerName = (containerPath as NSString).lastPathComponent
            if containerParent == containersRoot, isPlausibleIdentifierName(containerName) {
                return .containerCaches
            }
            return nil
        }

        guard isPlausibleIdentifierName(name) else { return nil }
        for root in libraryRoots(environment) where root.path == parent {
            if let ext = root.requiredExtension, (name as NSString).pathExtension.lowercased() != ext {
                return nil
            }
            if root.kind == .groupContainer, teamIDPrefix(of: name) == nil {
                return nil
            }
            return root.kind
        }
        return nil
    }

    // MARK: - Bundle ID matching

    /// Extensions macOS appends to a bundle ID for per-app files.
    static let bundleIDFileExtensions = ["plist", "savedstate", "binarycookies"]

    /// True when `entryName` is exactly `bundleID`, or starts with `bundleID + "."`
    /// (e.g. `com.foo.bar.plist`, `com.foo.bar.helper`). Never matches `com.foo.barista`.
    /// Short two-part IDs (`com.foo`) only match exactly, plus a known file extension, so they
    /// can't claim a whole vendor namespace.
    public static func name(_ entryName: String, matchesBundleID bundleID: String) -> Bool {
        BundleIDPattern(bundleID).matches(lowercasedName: entryName.lowercased())
    }

    /// A reverse-DNS style name with at least two non-empty components and no unusual characters.
    public static func isPlausibleIdentifierName(_ name: String) -> Bool {
        guard !name.hasPrefix("."), name.count <= 255 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_ "))
        guard name.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { !$0.isEmpty }
    }

    /// A valid bundle identifier: reverse-DNS, two or more components, no spaces.
    public static func isValidBundleID(_ id: String) -> Bool {
        !id.contains(" ") && isPlausibleIdentifierName(id)
    }

    /// Returns the 10-character uppercase team ID that prefixes a group container name, if any.
    public static func teamIDPrefix(of groupName: String) -> String? {
        guard let dot = groupName.firstIndex(of: ".") else { return nil }
        let team = String(groupName[..<dot])
        guard isValidTeamID(team), groupName.index(after: dot) < groupName.endIndex else { return nil }
        return team
    }

    public static func isValidTeamID(_ team: String) -> Bool {
        team.count == 10 && team.unicodeScalars.allSatisfy {
            ("A"..."Z").contains($0) || ("0"..."9").contains($0)
        }
    }
}

/// The strings `AppOwnedLocation.name(_:matchesBundleID:)` compares a name with, built once per bundle ID
/// because leftover matching checks every Library entry against every known app.
struct BundleIDPattern: Sendable {
    let bundleID: String
    /// Lowercased names that match as a whole. Empty for an empty bundle ID, which matches nothing.
    private let exactNames: [String]
    /// Lowercased `bundleID + "."`, or nil when the ID is too short to claim everything below it.
    private let prefix: String?

    init(_ bundleID: String) {
        self.bundleID = bundleID
        let id = bundleID.lowercased()
        exactNames = id.isEmpty ? [] : [id] + AppOwnedLocation.bundleIDFileExtensions.map { id + "." + $0 }
        prefix = id.split(separator: ".").count >= 3 ? id + "." : nil
    }

    /// Compares whole strings on purpose. Checking for the ID first and the dot after it gives other
    /// owners: Swift compares characters, and some (U+0D4E) join with the dot that follows them.
    func matches(lowercasedName name: String) -> Bool {
        if exactNames.contains(where: { name == $0 }) { return true }
        guard let prefix else { return false }
        return name.hasPrefix(prefix)
    }
}
