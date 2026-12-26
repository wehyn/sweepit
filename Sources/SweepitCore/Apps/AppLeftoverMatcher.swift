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
/// install, a group shared by several apps of one team), it is assigned to nobody. Apps Sweepit
/// doesn't list count too.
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
    /// - Parameter otherApps: Apps Sweepit doesn't list (system apps, apps in subfolders or behind
    ///   symlinks). Their data is never assigned to a listed app.
    public func match(
        apps: [InstalledApp],
        otherApps: [UnlistedApp],
        entries: [AppLibraryEntry]
    ) -> [String: [AppFolder]] {
        let ids = apps.map { BundleIDPattern($0.bundleID.lowercased()) }
        let others = Set(otherApps.compactMap { $0.bundleID?.lowercased() }).map(BundleIDPattern.init)
        var result: [String: [AppFolder]] = [:]

        for entry in entries {
            let owner: Int? = switch entry.location {
            case .groupContainer:
                groupContainerOwner(entry.name, apps: apps, ids: ids, others: others, otherSigning: otherApps.map(\.signing))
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
    static func nameOwner(_ name: String, ids: [BundleIDPattern], others: [BundleIDPattern]) -> NameMatch {
        let name = name.lowercased()
        var bestLength = -1
        var owners: [Int] = []
        for (index, id) in ids.enumerated() where id.matches(lowercasedName: name) {
            let length = id.bundleID.count
            if length > bestLength {
                bestLength = length
                owners = [index]
            } else if length == bestLength {
                owners.append(index)
            }
        }
        let otherClaims = others.contains { $0.matches(lowercasedName: name) && $0.bundleID.count >= bestLength }
        if otherClaims { return .ambiguous }
        switch owners.count {
        case 0: return .none
        case 1: return .owner(owners[0])
        default: return .ambiguous
        }
    }

    /// `<TEAMID>.<rest>` belongs to an app with that team ID whose bundle ID matches `<rest>`, or whose
    /// signature lists the group. A group claimed by two or more apps, listed or not, is shared and
    /// left alone.
    func groupContainerOwner(
        _ name: String,
        apps: [InstalledApp],
        ids: [BundleIDPattern],
        others: [BundleIDPattern],
        otherSigning: [AppSigningInfo?]
    ) -> Int? {
        func isListed(in signing: AppSigningInfo) -> Bool {
            signing.applicationGroups.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        guard let team = AppOwnedLocation.teamIDPrefix(of: name) else { return nil }
        if otherSigning.contains(where: { $0.map(isListed) ?? false }) { return nil }
        let rest = String(name.dropFirst(team.count + 1))
        var claimants = Set<Int>()
        var ownerByName: Int?

        switch Self.nameOwner(rest, ids: ids, others: others) {
        case .ambiguous:
            return nil
        case let .owner(index) where apps[index].signing.teamID == team:
            claimants.insert(index)
            ownerByName = index
        default:
            break
        }
        for (index, app) in apps.enumerated() where app.signing.teamID == team && isListed(in: app.signing) {
            claimants.insert(index)
        }
        guard claimants.count == 1, let owner = claimants.first else { return nil }
        // An app with an unreadable signature might share this group; only the name rules that out.
        if owner != ownerByName, otherSigning.contains(where: { $0 == nil }) { return nil }
        return owner
    }

    /// A LaunchAgent belongs to an app when its file name or `Label` matches the bundle ID, it lists the
    /// bundle ID in `AssociatedBundleIdentifiers`, or its program lives inside the app bundle. One that
    /// also lists another known app there is shared and left alone.
    func launchAgentOwner(
        _ entry: AppLibraryEntry,
        apps: [InstalledApp],
        ids: [BundleIDPattern],
        others: [BundleIDPattern]
    ) -> Int? {
        let ownerByFileName = Self.nameOwner(entry.name, ids: ids, others: others)
        if ownerByFileName == .ambiguous { return nil }
        guard let plist = Self.readLaunchAgent(at: entry.path) else { return ownerByFileName.index }

        let associated: [String] = if let list = plist["AssociatedBundleIdentifiers"] as? [String] {
            list
        } else if let single = plist["AssociatedBundleIdentifiers"] as? String {
            [single]
        } else {
            []
        }
        var claimants = Set<Int>()
        for value in associated.map({ $0.lowercased() }) {
            if others.contains(where: { $0.bundleID == value }) { return nil }
            for (index, id) in ids.enumerated() where id.bundleID == value {
                claimants.insert(index)
            }
        }
        if let index = ownerByFileName.index {
            return claimants.isSubset(of: [index]) ? index : nil
        }

        if let label = plist["Label"] as? String {
            switch Self.nameOwner(label, ids: ids, others: others) {
            case let .owner(index): claimants.insert(index)
            case .ambiguous: return nil
            case .none: break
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
