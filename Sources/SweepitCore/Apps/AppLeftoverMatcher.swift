import Darwin
import Foundation

/// One candidate entry in an app-owned Library folder.
public struct AppLibraryEntry: Hashable, Sendable {
    public let name: String
    public let path: String
    public let location: AppLocationKind
    public let entryKind: FileEntryKind
}

/// Assigns Library leftovers to installed apps.
///
/// Matching is strictly by bundle ID: an entry belongs to an app when its name is the bundle ID or
/// starts with `bundleID.`. Group containers additionally need the app's team ID prefix. Display names
/// are never used. When an entry could belong to more than one app (a longer bundle ID, a duplicate
/// install, a group shared by several apps of one team), it is assigned to nobody.
public struct AppLeftoverMatcher: Sendable {
    public let environment: ProbeEnvironment

    /// LaunchAgent plists larger than this are not parsed.
    static let maxLaunchAgentBytes: Int64 = 512 * 1024

    public init(environment: ProbeEnvironment) {
        self.environment = environment
    }

    /// Lists each app-owned Library folder once. Symlinks, hidden and special entries are skipped.
    public func indexLibrary() -> [AppLibraryEntry] {
        var entries: [AppLibraryEntry] = []
        for root in AppOwnedLocation.libraryRoots(environment) {
            POSIXWalk.forEachEntry(in: root.path) { name in
                let path = POSIXWalk.childPath(root.path, name)
                guard AppOwnedLocation.classify(path, environment: environment) == root.kind,
                      let kind = Self.entryKind(atPath: path),
                      root.entryKind == nil || root.entryKind == kind
                else { return }
                entries.append(AppLibraryEntry(name: name, path: path, location: root.kind, entryKind: kind))
            }
        }
        return entries
    }

    /// Returns leftovers keyed by app bundle path. Sizes are left at zero.
    ///
    /// - Parameter otherKnownBundleIDs: Bundle IDs of apps Sweepit doesn't list (system apps, apps in
    ///   subfolders). Their data is never assigned to a listed app.
    public func match(
        apps: [InstalledApp],
        otherKnownBundleIDs: Set<String>,
        entries: [AppLibraryEntry]
    ) -> [String: [AppFolder]] {
        let ids = apps.map { $0.bundleID.lowercased() }
        let others = Set(otherKnownBundleIDs.map { $0.lowercased() })
        var result: [String: [AppFolder]] = [:]

        for entry in entries {
            let owner: Int? = switch entry.location {
            case .groupContainer:
                groupContainerOwner(entry.name, apps: apps, ids: ids, others: others)
            case .launchAgent:
                launchAgentOwner(entry, apps: apps, ids: ids, others: others)
            default:
                Self.nameOwner(entry.name, ids: ids, others: others).index
            }
            guard let owner else { continue }

            let app = apps[owner]
            result[app.bundlePath, default: []].append(
                AppFolder(path: entry.path, location: entry.location, entryKind: entry.entryKind)
            )
            if entry.location == .container, let caches = containerCachesFolder(for: entry.path) {
                result[app.bundlePath, default: []].append(caches)
            }
        }
        return result
    }

    // MARK: - Ownership rules

    enum NameMatch: Equatable {
        case none
        case ambiguous
        case owner(Int)

        var index: Int? {
            if case let .owner(index) = self { return index }
            return nil
        }
    }

    /// The listed app with the longest bundle ID that `name` matches, if exactly one app has it
    /// and no unlisted app has an equally or more specific bundle ID.
    static func nameOwner(_ name: String, ids: [String], others: Set<String>) -> NameMatch {
        var bestLength = -1
        var owners: [Int] = []
        for (index, id) in ids.enumerated() where AppOwnedLocation.name(name, matchesBundleID: id) {
            if id.count > bestLength {
                bestLength = id.count
                owners = [index]
            } else if id.count == bestLength {
                owners.append(index)
            }
        }
        let otherClaims = others.contains { AppOwnedLocation.name(name, matchesBundleID: $0) && $0.count >= bestLength }
        if otherClaims { return .ambiguous }
        switch owners.count {
        case 0: return .none
        case 1: return .owner(owners[0])
        default: return .ambiguous
        }
    }

    /// `<TEAMID>.<rest>` belongs to an app with that team ID whose bundle ID matches `<rest>`, or whose
    /// signature lists the group. A group claimed by two or more apps is shared and left alone.
    func groupContainerOwner(_ name: String, apps: [InstalledApp], ids: [String], others: Set<String>) -> Int? {
        guard let team = AppOwnedLocation.teamIDPrefix(of: name) else { return nil }
        let rest = String(name.dropFirst(team.count + 1))
        var claimants = Set<Int>()

        switch Self.nameOwner(rest, ids: ids, others: others) {
        case .ambiguous:
            return nil
        case let .owner(index) where apps[index].signing.teamID == team:
            claimants.insert(index)
        default:
            break
        }
        for (index, app) in apps.enumerated() where app.signing.teamID == team {
            if app.signing.applicationGroups.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                claimants.insert(index)
            }
        }
        return claimants.count == 1 ? claimants.first : nil
    }

    /// A LaunchAgent belongs to an app when its file name or `Label` matches the bundle ID, it lists the
    /// bundle ID in `AssociatedBundleIdentifiers`, or its program lives inside the app bundle.
    func launchAgentOwner(_ entry: AppLibraryEntry, apps: [InstalledApp], ids: [String], others: Set<String>) -> Int? {
        switch Self.nameOwner(entry.name, ids: ids, others: others) {
        case let .owner(index): return index
        case .ambiguous: return nil
        case .none: break
        }

        guard let plist = Self.readLaunchAgent(at: entry.path) else { return nil }
        var claimants = Set<Int>()

        if let label = plist["Label"] as? String {
            switch Self.nameOwner(label, ids: ids, others: others) {
            case let .owner(index): claimants.insert(index)
            case .ambiguous: return nil
            case .none: break
            }
        }

        let associated: [String] = if let list = plist["AssociatedBundleIdentifiers"] as? [String] {
            list
        } else if let single = plist["AssociatedBundleIdentifiers"] as? String {
            [single]
        } else {
            []
        }
        for value in associated.map({ $0.lowercased() }) {
            if others.contains(value) { return nil }
            for (index, id) in ids.enumerated() where id == value {
                claimants.insert(index)
            }
        }

        var programs: [String] = []
        if let program = plist["Program"] as? String { programs.append(program) }
        if let first = (plist["ProgramArguments"] as? [String])?.first { programs.append(first) }
        for program in programs where program.hasPrefix("/") {
            let normalized = PathValidator.normalize(program)
            for (index, app) in apps.enumerated() where normalized.hasPrefix(app.bundlePath + "/") {
                claimants.insert(index)
            }
        }

        return claimants.count == 1 ? claimants.first : nil
    }

    // MARK: - Filesystem helpers

    private func containerCachesFolder(for containerPath: String) -> AppFolder? {
        var current = containerPath
        for component in AppOwnedLocation.containerCachesRelative.split(separator: "/") {
            current = POSIXWalk.childPath(current, String(component))
            guard Self.entryKind(atPath: current) == .directory else { return nil }
        }
        return AppFolder(path: current, location: .containerCaches, entryKind: .directory)
    }

    /// `.file` or `.directory` for regular entries, nil for symlinks, special files and missing paths.
    static func entryKind(atPath path: String) -> FileEntryKind? {
        guard case let .success(st) = POSIXWalk.lstatEntry(path) else { return nil }
        switch st.st_mode & S_IFMT {
        case S_IFREG: return .file
        case S_IFDIR: return .directory
        default: return nil
        }
    }

    static func readLaunchAgent(at path: String) -> [String: Any]? {
        guard case let .success(st) = POSIXWalk.lstatEntry(path),
              (st.st_mode & S_IFMT) == S_IFREG,
              Int64(st.st_size) <= maxLaunchAgentBytes,
              let data = FileManager.default.contents(atPath: path)
        else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}
