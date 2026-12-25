import Foundation

/// Describes an active running application that owns a candidate cache or storage target.
public struct RunningAppConflict: Equatable, Hashable, Sendable {
    public let itemID: String
    public let childID: String?
    public let matchedBundleID: String
    public let displayName: String

    public init(
        itemID: String,
        childID: String? = nil,
        matchedBundleID: String,
        displayName: String
    ) {
        self.itemID = itemID
        self.childID = childID
        self.matchedBundleID = matchedBundleID
        self.displayName = displayName
    }
}

/// Identifies scan items and cache folders belonging to currently running applications.
public struct RunningAppDetector: Sendable {
    /// Known macOS bundle identifiers associated with Sweepit's dedicated probes.
    public static let probeBundleIdentifiers: [String: [String]] = [
        "xcode-derived-data": ["com.apple.dt.Xcode"],
        SimulatorRuntimesProbe.devicesItemID: ["com.apple.iphonesimulator", "com.apple.dt.Xcode"],
        SimulatorRuntimesProbe.imagesItemID: ["com.apple.iphonesimulator", "com.apple.dt.Xcode"],
        "chrome-cache": [
            "com.google.Chrome",
            "com.google.Chrome.beta",
            "com.google.Chrome.canary",
            "com.google.Chrome.dev"
        ],
        "spotify-cache": ["com.spotify.client"],
        "discord-cache": [
            "com.hnc.Discord",
            "com.hnc.DiscordPTB",
            "com.hnc.DiscordCanary"
        ]
    ]

    public init() {}

    /// Returns all running-app conflicts across the provided scan items.
    public func detectConflicts(
        for items: [ScanItem],
        runningBundleIDs: Set<String>,
        runningAppNames: Set<String> = [],
        commandLines: [String] = []
    ) -> [RunningAppConflict] {
        guard !runningBundleIDs.isEmpty || !runningAppNames.isEmpty || !commandLines.isEmpty else { return [] }
        let normalizedRunning = runningBundleIDs.map { ($0.lowercased(), $0) }
        let normalizedNames = Self.normalizeAppNames(runningAppNames)
        var conflicts: [RunningAppConflict] = []

        for item in items {
            if item.children.isEmpty {
                if let matched = matchItem(
                    item,
                    normalizedRunning: normalizedRunning,
                    normalizedNames: normalizedNames
                ) ?? processMatch(item.targetPaths, commandLines) {
                    conflicts.append(
                        RunningAppConflict(
                            itemID: item.id,
                            matchedBundleID: matched,
                            displayName: item.title
                        )
                    )
                }
            } else {
                for child in item.children {
                    if let matched = matchChild(
                        child,
                        in: item,
                        normalizedRunning: normalizedRunning,
                        normalizedNames: normalizedNames
                    ) ?? processMatch([child.path], commandLines) {
                        conflicts.append(
                            RunningAppConflict(
                                itemID: item.id,
                                childID: child.id,
                                matchedBundleID: matched,
                                displayName: conflictDisplayName(for: child, in: item)
                            )
                        )
                    }
                }
            }
        }

        return conflicts
    }

    /// Returns the matching running bundle ID (or running app name fallback) if `item` belongs to a running app.
    public func runningBundleID(
        for item: ScanItem,
        runningBundleIDs: Set<String>,
        runningAppNames: Set<String> = []
    ) -> String? {
        guard !runningBundleIDs.isEmpty || !runningAppNames.isEmpty else { return nil }
        let normalizedRunning = runningBundleIDs.map { ($0.lowercased(), $0) }
        let normalizedNames = Self.normalizeAppNames(runningAppNames)
        return matchItem(item, normalizedRunning: normalizedRunning, normalizedNames: normalizedNames)
    }

    /// Returns the matching running bundle ID (or running app name fallback) if `child` belongs to a running app.
    public func runningBundleID(
        for child: ScanChildItem,
        runningBundleIDs: Set<String>,
        runningAppNames: Set<String> = []
    ) -> String? {
        guard !runningBundleIDs.isEmpty || !runningAppNames.isEmpty else { return nil }
        let normalizedRunning = runningBundleIDs.map { ($0.lowercased(), $0) }
        let normalizedNames = Self.normalizeAppNames(runningAppNames)
        return matchChild(child, in: nil, normalizedRunning: normalizedRunning, normalizedNames: normalizedNames)
    }

    /// Returns the matching running bundle ID (or running app name fallback) for `child` inside `item`.
    public func runningBundleID(
        for child: ScanChildItem,
        in item: ScanItem,
        runningBundleIDs: Set<String>,
        runningAppNames: Set<String> = []
    ) -> String? {
        guard !runningBundleIDs.isEmpty || !runningAppNames.isEmpty else { return nil }
        let normalizedRunning = runningBundleIDs.map { ($0.lowercased(), $0) }
        let normalizedNames = Self.normalizeAppNames(runningAppNames)
        return matchChild(child, in: item, normalizedRunning: normalizedRunning, normalizedNames: normalizedNames)
    }

    /// Returns the matching running bundle ID if the app `bundleID`, or one of its helpers, is running.
    public func runningBundleID(
        forAppBundleID bundleID: String,
        runningBundleIDs: Set<String>
    ) -> String? {
        guard !runningBundleIDs.isEmpty else { return nil }
        let normalizedRunning = runningBundleIDs.map { ($0.lowercased(), $0) }
        return firstMatchingBundleID(candidates: [bundleID], normalizedRunning: normalizedRunning)
    }

    private func processMatch(_ paths: [String], _ commandLines: [String]) -> String? {
        paths.contains { PathsInUse.contains($0, commandLines: commandLines) } ? PathsInUse.processLabel : nil
    }

    private func matchItem(
        _ item: ScanItem,
        normalizedRunning: [(lower: String, original: String)],
        normalizedNames: [(lower: String, compact: String, strippedCompact: String, original: String)]
    ) -> String? {
        var candidates = Self.probeBundleIdentifiers[item.id] ?? []
        if let hint = item.bundleIdentifierHint, !candidates.contains(hint) {
            candidates.append(hint)
        }
        if !candidates.isEmpty,
           let matched = firstMatchingBundleID(candidates: candidates, normalizedRunning: normalizedRunning) {
            return matched
        }

        if !normalizedNames.isEmpty {
            let nameCandidates = appNameCandidates(for: item)
            if let matchedName = firstMatchingAppName(candidates: nameCandidates, normalizedNames: normalizedNames) {
                return matchedName
            }
        }
        return nil
    }

    private func matchChild(
        _ child: ScanChildItem,
        in item: ScanItem?,
        normalizedRunning: [(lower: String, original: String)],
        normalizedNames: [(lower: String, compact: String, strippedCompact: String, original: String)]
    ) -> String? {
        var candidates = item.flatMap { Self.probeBundleIdentifiers[$0.id] } ?? []
        if let hint = child.bundleIdentifierHint {
            candidates.append(hint)
        }
        if let parentHint = item?.bundleIdentifierHint, !candidates.contains(parentHint) {
            candidates.append(parentHint)
        }
        let folderName = (child.path as NSString).lastPathComponent
        if OtherUserCachesProbe.looksLikeBundleIdentifier(folderName),
           !candidates.contains(folderName) {
            candidates.append(folderName)
        }
        if !candidates.isEmpty,
           let matched = firstMatchingBundleID(candidates: candidates, normalizedRunning: normalizedRunning) {
            return matched
        }
        // Cache folder names are looser evidence, down to a vendor's `com.brave`. A wrong match only skips a cache.
        if let owners = UserCacheRules.possibleOwners(ofCacheAt: child.path),
           let matched = firstMatchingBundleID(
               candidates: owners.bundleIDs, normalizedRunning: normalizedRunning, minimumParts: 2
           ) {
            return matched
        }

        if !normalizedNames.isEmpty {
            let nameCandidates = appNameCandidates(for: child, in: item)
            if let matchedName = firstMatchingAppName(candidates: nameCandidates, normalizedNames: normalizedNames) {
                return matchedName
            }
        }
        return nil
    }

    private func conflictDisplayName(for child: ScanChildItem, in item: ScanItem) -> String {
        if item.id.hasPrefix(AppSupportCachesProbe.itemIDPrefix) {
            return item.title
        }
        if item.id == AppSupportServiceWorkersProbe.itemID,
           let separatorRange = child.title.range(of: " · ") {
            return String(child.title[..<separatorRange.lowerBound])
        }
        return child.title
    }

    private func appNameCandidates(for item: ScanItem) -> [String] {
        var names: [String] = []
        if item.id.hasPrefix(AppSupportCachesProbe.itemIDPrefix) {
            let folderName = String(item.id.dropFirst(AppSupportCachesProbe.itemIDPrefix.count))
            if !folderName.isEmpty {
                names.append(folderName)
                let stripped = AppSupportAppResolver.stripChannelSuffix(folderName)
                if stripped != folderName { names.append(stripped) }
            }
            if item.title.hasSuffix(" cache") {
                names.append(String(item.title.dropLast(" cache".count)))
            }
        }
        return names
    }

    private func appNameCandidates(for child: ScanChildItem, in item: ScanItem?) -> [String] {
        var names: [String] = []
        if let appFolder = Self.applicationSupportTopLevelFolder(for: child.path) {
            names.append(appFolder)
            let stripped = AppSupportAppResolver.stripChannelSuffix(appFolder)
            if stripped != appFolder { names.append(stripped) }
        }
        names += UserCacheRules.possibleOwners(ofCacheAt: child.path)?.names ?? []
        if let item {
            names.append(contentsOf: appNameCandidates(for: item))
            if item.id == AppSupportServiceWorkersProbe.itemID,
               let separatorRange = child.title.range(of: " · ") {
                names.append(String(child.title[..<separatorRange.lowerBound]))
            }
        }
        return names
    }

    private static func applicationSupportTopLevelFolder(for path: String) -> String? {
        let marker = "/Library/Application Support/"
        guard let range = path.range(of: marker) else { return nil }
        let remainder = path[range.upperBound...]
        guard let first = remainder.split(separator: "/").first else { return nil }
        return String(first)
    }

    private static func normalizeAppNames(
        _ names: Set<String>
    ) -> [(lower: String, compact: String, strippedCompact: String, original: String)] {
        names.compactMap { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let lower = trimmed.lowercased()
            let compact = AppSupportAppResolver.compactKey(trimmed)
            let stripped = AppSupportAppResolver.stripChannelSuffix(trimmed)
            let strippedCompact = AppSupportAppResolver.compactKey(stripped)
            return (lower: lower, compact: compact, strippedCompact: strippedCompact, original: trimmed)
        }
    }

    private func firstMatchingAppName(
        candidates: [String],
        normalizedNames: [(lower: String, compact: String, strippedCompact: String, original: String)]
    ) -> String? {
        for candidate in candidates {
            let lower = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let compact = AppSupportAppResolver.compactKey(candidate)
            guard !lower.isEmpty else { continue }

            for entry in normalizedNames {
                if entry.lower == lower {
                    return entry.original
                }
                if !compact.isEmpty && compact.count >= 3 && (entry.compact == compact || entry.strippedCompact == compact) {
                    return entry.original
                }
            }
        }
        return nil
    }

    private func firstMatchingBundleID(
        candidates: [String],
        normalizedRunning: [(lower: String, original: String)],
        minimumParts: Int = 3
    ) -> String? {
        for candidate in candidates {
            let candidateLower = candidate.lowercased()
            let candidateParts = candidateLower.split(separator: ".").count

            for (runningLower, runningOriginal) in normalizedRunning {
                if candidateLower == runningLower {
                    return runningOriginal
                }
                let runningParts = runningLower.split(separator: ".").count
                // Match helper/updater sub-bundles (e.g. com.microsoft.VSCode.ShipIt <-> com.microsoft.VSCode).
                if runningParts >= minimumParts && candidateLower.hasPrefix(runningLower + ".") {
                    return runningOriginal
                }
                if candidateParts >= minimumParts && runningLower.hasPrefix(candidateLower + ".") {
                    return runningOriginal
                }
            }
        }
        return nil
    }
}
