import Foundation
import Testing
@testable import SweepitCore

/// The matching rules as they were before `BundleIDPattern`, copied verbatim. They decide which files an
/// uninstall offers to delete, so the current ones must agree with them on every input.
private enum Reference {
    static let bundleIDFileExtensions = ["plist", "savedstate", "binarycookies"]

    static func name(_ entryName: String, matchesBundleID bundleID: String) -> Bool {
        let name = entryName.lowercased()
        let id = bundleID.lowercased()
        guard !id.isEmpty else { return false }
        if name == id || bundleIDFileExtensions.contains(where: { name == id + "." + $0 }) {
            return true
        }
        return id.split(separator: ".").count >= 3 && name.hasPrefix(id + ".")
    }

    static func nameOwner(_ name: String, ids: [String], others: Set<String>) -> AppLeftoverMatcher.NameMatch {
        var bestLength = -1
        var owners: [Int] = []
        for (index, id) in ids.enumerated() where Reference.name(name, matchesBundleID: id) {
            if id.count > bestLength {
                bestLength = id.count
                owners = [index]
            } else if id.count == bestLength {
                owners.append(index)
            }
        }
        let otherClaims = others.contains { Reference.name(name, matchesBundleID: $0) && $0.count >= bestLength }
        if otherClaims { return .ambiguous }
        switch owners.count {
        case 0: return .none
        case 1: return .owner(owners[0])
        default: return .ambiguous
        }
    }
}

/// SplitMix64, so every run compares the same names.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite("Leftover matching")
struct AppLeftoverMatcherTests {
    private static let team = "ABCDE12345"

    private static let fixedIDs = [
        "", ".", "..", "...", "com", "com.", ".com", "com.foo", "com.foo.", "com..foo", "com.foo.bar", "COM.Foo.Bar",
        "com.foo.bar.", "com.foo..bar", ".com.foo.bar", "com.foo.bar.baz", "com.foo.barista", "com.foo.plist",
        "com.foo.bar.plist", "com.foo.bar.\u{0D4E}", "com.foo.bar\u{0D4E}", "com.foo.\u{0D4E}", "com.foo\u{0D4E}",
        "com.foo.bar\u{0301}", "com.foo.\u{0301}bar", "com.foo.caf\u{E9}", "com.foo.cafe\u{0301}", "com.foo.CAF\u{C9}",
        "com.foo.\u{130}", "com.foo.i\u{0307}", "com.foo.stra\u{DF}e", "com.foo.STRASSE", "com.foo.\u{1E9E}",
        "group.com.foo.bar", "\(team).com.foo.bar", "com.foo.bar\r", "com.foo.\u{AC00}", "com.foo.\u{1100}\u{1161}"
    ]

    private static let suffixes = [
        "", ".", ".plist", ".PLIST", ".savedState", ".binarycookies", ".helper", ".plist.lockfile", "ista", "plist",
        "\u{0301}", "\u{0301}.plist", ".\u{0301}plist", "\u{0D4E}", "\u{0D4E}.plist", ".\u{0D4E}",
        ".\u{0D4E}.plist", "\u{200D}.plist"
    ]

    private static let pieces = [
        "com", "foo", "bar", "Foo", "BAR", "a", "", ".", ".", "\u{0D4E}", "\u{130}", "i", "\u{0307}", "\u{DF}", "SS",
        "\u{1E9E}", "e\u{0301}", "\u{E9}", "\u{0301}", "\u{0323}", "plist", "savedState", "-", "_", " ", "\u{3A3}", "\u{1F1EA}"
    ]

    private static func randomID(_ random: inout SeededGenerator) -> String {
        if Int.random(in: 0..<4, using: &random) == 0 { return fixedIDs.randomElement(using: &random)! }
        return (0..<Int.random(in: 1...5, using: &random)).map { _ in
            (0..<Int.random(in: 1...2, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
        }.joined(separator: ".")
    }

    /// Mostly variations of `id`, so that many of them match.
    private static func randomName(from id: String, _ random: inout SeededGenerator) -> String {
        var name = id
        if Int.random(in: 0..<8, using: &random) == 0 { name = "\(team)." + name }
        name += suffixes.randomElement(using: &random)!
        if Int.random(in: 0..<4, using: &random) == 0 { name += "." + pieces.randomElement(using: &random)! }
        switch Int.random(in: 0..<8, using: &random) {
        case 0: name = name.uppercased()
        case 1: name = name.lowercased()
        case 2: name = name.precomposedStringWithCanonicalMapping
        case 3: name = name.decomposedStringWithCanonicalMapping
        case 4:
            var scalars = Array(name.unicodeScalars)
            if !scalars.isEmpty { scalars.remove(at: Int.random(in: 0..<scalars.count, using: &random)) }
            name = String(String.UnicodeScalarView(scalars))
        default: break
        }
        return name
    }

    private static func nameOwner(_ name: String, ids: [String], others: Set<String>) -> AppLeftoverMatcher.NameMatch {
        AppLeftoverMatcher.nameOwner(name, ids: ids.map(BundleIDPattern.init), others: others.map(BundleIDPattern.init))
    }

    @Test("A name matches a bundle ID exactly when it did before")
    func sameMatches() {
        var names = Set(Self.fixedIDs.flatMap { id in Self.suffixes.map { id + $0 } })
        for id in Self.fixedIDs {
            names.formUnion(["\(Self.team).\(id)", "group.\(id)", id.uppercased(), "\(id).plist".uppercased()])
        }
        var matches = 0
        var differences: [String] = []
        for name in names {
            for id in Self.fixedIDs {
                let expected = Reference.name(name, matchesBundleID: id)
                if expected { matches += 1 }
                if AppOwnedLocation.name(name, matchesBundleID: id) != expected {
                    differences.append("\(name.debugDescription) with \(id.debugDescription)")
                }
            }
        }
        #expect(differences.isEmpty)
        #expect(matches > 500)
    }

    @Test("Random names go to the same owner as before")
    func sameOwners() {
        var random = SeededGenerator(state: 20_261_226)
        var owned = 0, ambiguous = 0, unowned = 0
        var differences: [String] = []
        for _ in 0..<250 {
            let ids = (0..<Int.random(in: 1...8, using: &random)).map { _ in Self.randomID(&random).lowercased() }
            let others = Set((0..<Int.random(in: 0...3, using: &random)).map { _ in Self.randomID(&random).lowercased() })
            for _ in 0..<12 {
                let name = Self.randomName(from: (ids + others).randomElement(using: &random)!, &random)
                let expected = Reference.nameOwner(name, ids: ids, others: others)
                switch expected {
                case .owner: owned += 1
                case .ambiguous: ambiguous += 1
                case .none: unowned += 1
                }
                if Self.nameOwner(name, ids: ids, others: others) != expected {
                    differences.append("\(name.debugDescription) with \(ids) and \(others)")
                }
            }
        }
        #expect(differences.isEmpty)
        #expect(owned > 200 && ambiguous > 200 && unowned > 200)
    }

    // MARK: - The whole match

    private static func app(_ bundleID: String, _ index: Int) -> InstalledApp {
        InstalledApp(
            bundlePath: "/Applications/\(index).app",
            displayName: "\(index)",
            bundleID: bundleID,
            signing: AppSigningInfo(teamID: team)
        )
    }

    /// The paths each app gets. Nothing at them exists, so launch agents go by file name alone.
    private static func match(_ entries: [AppLibraryEntry], apps: [InstalledApp], others: [String] = []) -> [String: [String]] {
        AppLeftoverMatcher(environment: ProbeEnvironment(homeDirectory: "/nonexistent-sweepit", localSnapshotLister: { [] }))
            .match(
                apps: apps,
                otherApps: others.map { UnlistedApp(bundleID: $0, signing: AppSigningInfo(teamID: nil)) },
                entries: entries
            )
            .mapValues { $0.map(\.path) }
    }

    private static func entry(_ name: String, _ location: AppLocationKind) -> AppLibraryEntry {
        AppLibraryEntry(
            name: name,
            path: "/nonexistent-sweepit/\(location.rawValue)/\(name)",
            location: location,
            entryKind: .directory
        )
    }

    @Test("An ID ending in a character that joins with the dot keeps its own files", arguments: [false, true])
    func joiningCharacter(longerFirst: Bool) {
        let short = Self.app("com.foo.bar", 0)
        let long = Self.app("com.foo.bar.\u{0D4E}", 1)
        let shortEntries = [
            Self.entry("com.foo.bar.plist", .preferences),
            Self.entry("com.foo.bar.helper", .caches),
            Self.entry("\(Self.team).com.foo.bar", .groupContainer)
        ]
        let longEntries = [
            Self.entry("com.foo.bar.\u{0D4E}.plist", .preferences),
            Self.entry("com.foo.bar.\u{0D4E}", .caches),
            Self.entry("com.foo.bar.\u{0D4E}.savedState", .savedState),
            Self.entry("com.foo.bar.\u{0D4E}.plist", .launchAgent),
            Self.entry("\(Self.team).com.foo.bar.\u{0D4E}.plist", .groupContainer)
        ]
        let found = Self.match(shortEntries + longEntries, apps: longerFirst ? [long, short] : [short, long])
        #expect(found == [
            short.bundlePath: shortEntries.map(\.path),
            long.bundlePath: longEntries.map(\.path)
        ])
    }

    @Test("Every kind of entry goes to the same app as before")
    func sameLeftovers() {
        var random = SeededGenerator(state: 33)
        var assigned = 0
        for _ in 0..<80 {
            let apps = (0..<6).map { Self.app(Self.randomID(&random), $0) }
            let others = (0..<2).map { _ in Self.randomID(&random) }
            let ids = apps.map { $0.bundleID.lowercased() }
            let otherIDs = Set(others.map { $0.lowercased() })
            var entries: [AppLibraryEntry] = []
            var expected: [String: [String]] = [:]
            for _ in 0..<20 {
                let name = Self.randomName(from: (ids + others).randomElement(using: &random)!, &random)
                guard !name.isEmpty else { continue }
                let location = [AppLocationKind.caches, .preferences, .launchAgent, .groupContainer].randomElement(using: &random)!
                let isGroup = location == .groupContainer
                let entry = Self.entry(isGroup ? "\(Self.team).\(name)" : name, location)
                // A combining mark at the start of the name joins with the dot, so there is no team ID.
                if isGroup, AppOwnedLocation.teamIDPrefix(of: entry.name) == nil { continue }
                entries.append(entry)
                let rest = isGroup ? String(entry.name.dropFirst(Self.team.count + 1)) : name
                if let owner = Reference.nameOwner(rest, ids: ids, others: otherIDs).index {
                    expected[apps[owner].bundlePath, default: []].append(entry.path)
                    assigned += 1
                }
            }
            #expect(Self.match(entries, apps: apps, others: others) == expected)
        }
        #expect(assigned > 200)
    }
}
