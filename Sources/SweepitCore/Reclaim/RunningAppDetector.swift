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
        "simulator-runtimes": ["com.apple.iphonesimulator", "com.apple.dt.Xcode"],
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
        runningBundleIDs: Set<String>
    ) -> [RunningAppConflict] {
        guard !runningBundleIDs.isEmpty else { return [] }
        let normalizedRunning = runningBundleIDs.map { ($0.lowercased(), $0) }
        var conflicts: [RunningAppConflict] = []

        for item in items {
            if item.children.isEmpty {
                if let matched = matchBundleID(for: item, normalizedRunning: normalizedRunning) {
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
                    if let matched = matchBundleID(for: child, normalizedRunning: normalizedRunning) {
                        conflicts.append(
                            RunningAppConflict(
                                itemID: item.id,
                                childID: child.id,
                                matchedBundleID: matched,
                                displayName: child.title
                            )
                        )
                    }
                }
            }
        }

        return conflicts
    }

    /// Returns the matching running bundle ID if `item` (non-grouped) belongs to a running app.
    public func runningBundleID(
        for item: ScanItem,
        runningBundleIDs: Set<String>
    ) -> String? {
        guard !runningBundleIDs.isEmpty else { return nil }
        let normalizedRunning = runningBundleIDs.map { ($0.lowercased(), $0) }
        return matchBundleID(for: item, normalizedRunning: normalizedRunning)
    }

    /// Returns the matching running bundle ID if `child` belongs to a running app.
    public func runningBundleID(
        for child: ScanChildItem,
        runningBundleIDs: Set<String>
    ) -> String? {
        guard !runningBundleIDs.isEmpty else { return nil }
        let normalizedRunning = runningBundleIDs.map { ($0.lowercased(), $0) }
        return matchBundleID(for: child, normalizedRunning: normalizedRunning)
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

    private func matchBundleID(
        for item: ScanItem,
        normalizedRunning: [(lower: String, original: String)]
    ) -> String? {
        guard let candidates = Self.probeBundleIdentifiers[item.id] else {
            return nil
        }
        return firstMatchingBundleID(candidates: candidates, normalizedRunning: normalizedRunning)
    }

    private func matchBundleID(
        for child: ScanChildItem,
        normalizedRunning: [(lower: String, original: String)]
    ) -> String? {
        var candidates: [String] = []
        if let hint = child.bundleIdentifierHint {
            candidates.append(hint)
        }
        let folderName = (child.path as NSString).lastPathComponent
        if OtherUserCachesProbe.looksLikeBundleIdentifier(folderName),
           !candidates.contains(folderName) {
            candidates.append(folderName)
        }
        guard !candidates.isEmpty else { return nil }
        return firstMatchingBundleID(candidates: candidates, normalizedRunning: normalizedRunning)
    }

    private func firstMatchingBundleID(
        candidates: [String],
        normalizedRunning: [(lower: String, original: String)]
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
                if runningParts >= 3 && candidateLower.hasPrefix(runningLower + ".") {
                    return runningOriginal
                }
                if candidateParts >= 3 && runningLower.hasPrefix(candidateLower + ".") {
                    return runningOriginal
                }
            }
        }
        return nil
    }
}
