import Darwin
import Foundation

/// Resolved macOS application identity for a top-level `~/Library/Application Support/<Folder>` entry.
public struct ResolvedAppIdentity: Equatable, Hashable, Sendable {
    public let displayName: String
    public let bundleID: String?
    public let appBundlePath: String?

    public init(displayName: String, bundleID: String? = nil, appBundlePath: String? = nil) {
        self.displayName = displayName
        self.bundleID = bundleID
        self.appBundlePath = appBundlePath
    }
}

/// Maps a top-level `~/Library/Application Support` folder name (such as `Code`, `Cursor`, `Notion`,
/// `t3code-v2`, `Codex`, `Claude`, `Steam`, `net.imput.helium`, or an arbitrary Electron app) to its
/// installed macOS app bundle identifier and display name.
public struct AppSupportAppResolver: Sendable {
    private struct InstalledRecord: Sendable {
        let displayName: String
        let bundleID: String
        let bundlePath: String
        let compactKeys: [String]
    }

    private struct AliasEntry: Sendable {
        let bundleIDs: [String]
        let displayName: String
    }

    /// Known Application Support folder name aliases where the folder name differs from the app's
    /// bundle name or bundle identifier. Keys are lowercased.
    private static let knownAliases: [String: AliasEntry] = [
        "code": AliasEntry(bundleIDs: ["com.microsoft.VSCode"], displayName: "Visual Studio Code"),
        "code - insiders": AliasEntry(bundleIDs: ["com.microsoft.VSCodeInsiders"], displayName: "Visual Studio Code - Insiders"),
        "vscodium": AliasEntry(bundleIDs: ["com.vscodium"], displayName: "VSCodium"),
        "cursor": AliasEntry(bundleIDs: ["com.todesktop.230313mzl4w4u92"], displayName: "Cursor"),
        "windsurf": AliasEntry(bundleIDs: ["com.exafunction.windsurf"], displayName: "Windsurf"),
        "discord": AliasEntry(bundleIDs: ["com.hnc.Discord"], displayName: "Discord"),
        "discordptb": AliasEntry(bundleIDs: ["com.hnc.DiscordPTB"], displayName: "Discord PTB"),
        "discordcanary": AliasEntry(bundleIDs: ["com.hnc.DiscordCanary"], displayName: "Discord Canary"),
        "slack": AliasEntry(bundleIDs: ["com.tinyspeck.slackmacgap"], displayName: "Slack"),
        "notion": AliasEntry(bundleIDs: ["notion.id"], displayName: "Notion"),
        "claude": AliasEntry(bundleIDs: ["com.anthropic.claudefordesktop"], displayName: "Claude"),
        "codex": AliasEntry(bundleIDs: ["com.openai.codex"], displayName: "Codex"),
        "chatgpt": AliasEntry(bundleIDs: ["com.openai.chat"], displayName: "ChatGPT"),
        "steam": AliasEntry(bundleIDs: ["com.valvesoftware.steam"], displayName: "Steam"),
        "spotify": AliasEntry(bundleIDs: ["com.spotify.client"], displayName: "Spotify"),
        "figma": AliasEntry(bundleIDs: ["com.figma.Desktop"], displayName: "Figma"),
        "linear": AliasEntry(bundleIDs: ["com.linear"], displayName: "Linear"),
        "obsidian": AliasEntry(bundleIDs: ["md.obsidian"], displayName: "Obsidian"),
        "postman": AliasEntry(bundleIDs: ["com.postmanlabs.mac"], displayName: "Postman"),
        "arc": AliasEntry(bundleIDs: ["company.thebrowser.Browser"], displayName: "Arc"),
        "dia": AliasEntry(bundleIDs: ["company.thebrowser.dia"], displayName: "Dia"),
        "firefox": AliasEntry(
            bundleIDs: ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"],
            displayName: "Firefox"
        ),
        "zen": AliasEntry(bundleIDs: ["app.zen-browser.zen", "org.mozilla.com.zen.browser"], displayName: "Zen"),
        "bravesoftware": AliasEntry(bundleIDs: ["com.brave.Browser"], displayName: "Brave Browser"),
        "google": AliasEntry(bundleIDs: ["com.google.Chrome"], displayName: "Google Chrome"),
        "microsoft edge": AliasEntry(bundleIDs: ["com.microsoft.edgemac"], displayName: "Microsoft Edge"),
        "opera": AliasEntry(bundleIDs: ["com.operasoftware.Opera"], displayName: "Opera"),
        "vivaldi": AliasEntry(bundleIDs: ["com.vivaldi.Vivaldi"], displayName: "Vivaldi"),
        "whatsapp": AliasEntry(bundleIDs: ["net.whatsapp.WhatsApp"], displayName: "WhatsApp"),
        "telegram desktop": AliasEntry(bundleIDs: ["ru.keepcoder.Telegram", "org.telegram.desktop"], displayName: "Telegram"),
        "signal": AliasEntry(bundleIDs: ["org.whispersystems.signal-desktop"], displayName: "Signal"),
        "1password": AliasEntry(bundleIDs: ["com.1password.1password"], displayName: "1Password"),
        "raycast": AliasEntry(bundleIDs: ["com.raycast.macos"], displayName: "Raycast"),
        "warp": AliasEntry(bundleIDs: ["dev.warp.Warp-Stable"], displayName: "Warp"),
        "zed": AliasEntry(bundleIDs: ["dev.zed.Zed"], displayName: "Zed"),
        "antigravity": AliasEntry(bundleIDs: ["com.google.antigravity"], displayName: "Antigravity"),
        "t3code": AliasEntry(bundleIDs: [], displayName: "T3 Code"),
        "t3code-v2": AliasEntry(bundleIDs: [], displayName: "T3 Code"),
        "t3code-dev": AliasEntry(bundleIDs: [], displayName: "T3 Code")
    ]

    private let byBundleID: [String: InstalledRecord]
    private let byExactName: [String: InstalledRecord]
    private let byCompactName: [String: InstalledRecord]
    private let allRecords: [InstalledRecord]

    public init(environment: ProbeEnvironment) {
        var bundleIndex: [String: InstalledRecord] = [:]
        var exactIndex: [String: InstalledRecord] = [:]
        var compactIndex: [String: InstalledRecord] = [:]
        var records: [InstalledRecord] = []

        let searchDirs = [
            environment.systemPath("Applications"),
            environment.homePath("Applications"),
            environment.systemPath("Applications/Utilities")
        ]

        for dir in searchDirs {
            POSIXWalk.forEachEntry(in: dir) { name in
                guard !name.hasPrefix("."),
                      (name as NSString).pathExtension.lowercased() == "app"
                else { return }

                let bundlePath = POSIXWalk.childPath(dir, name)
                guard case let .success(st) = POSIXWalk.lstatEntry(bundlePath),
                      (st.st_mode & S_IFMT) == S_IFDIR,
                      let info = AppInventoryScanner.readInfoPlist(bundlePath: bundlePath),
                      let bundleID = info["CFBundleIdentifier"] as? String,
                      !bundleID.isEmpty
                else { return }

                let appFileName = String(name.dropLast(4))
                let bundleDisplayName = (info["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let bundleName = (info["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let executableName = (info["CFBundleExecutable"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

                let preferredName = [bundleDisplayName, appFileName, bundleName]
                    .compactMap { $0 }
                    .first { !$0.isEmpty } ?? appFileName

                let nameCandidates = [appFileName, bundleDisplayName, bundleName, executableName]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }

                let compactKeys = Array(Set(nameCandidates.map(Self.compactKey).filter { !$0.isEmpty }))
                let record = InstalledRecord(
                    displayName: preferredName,
                    bundleID: bundleID,
                    bundlePath: bundlePath,
                    compactKeys: compactKeys
                )
                records.append(record)

                let lowerID = bundleID.lowercased()
                if bundleIndex[lowerID] == nil {
                    bundleIndex[lowerID] = record
                }
                for candidate in nameCandidates {
                    let lower = candidate.lowercased()
                    if exactIndex[lower] == nil {
                        exactIndex[lower] = record
                    }
                    let compact = Self.compactKey(candidate)
                    if !compact.isEmpty && compactIndex[compact] == nil {
                        compactIndex[compact] = record
                    }
                }
            }
        }

        self.byBundleID = bundleIndex
        self.byExactName = exactIndex
        self.byCompactName = compactIndex
        self.allRecords = records
    }

    /// Resolves a top-level Application Support folder name to a display name and optional bundle ID.
    public func resolve(folderName: String) -> ResolvedAppIdentity {
        let lower = folderName.lowercased()

        // 1. Direct bundle-ID match (installed or reverse-DNS heuristic).
        if let installed = byBundleID[lower] {
            return ResolvedAppIdentity(
                displayName: installed.displayName,
                bundleID: installed.bundleID,
                appBundlePath: installed.bundlePath
            )
        }
        if OtherUserCachesProbe.looksLikeBundleIdentifier(folderName) {
            let friendly = Self.capitalizedFriendlyName(for: folderName)
            return ResolvedAppIdentity(displayName: friendly, bundleID: folderName)
        }

        // 2. Exact installed-app name match in /Applications or ~/Applications.
        if let installed = byExactName[lower] {
            return ResolvedAppIdentity(
                displayName: installed.displayName,
                bundleID: installed.bundleID,
                appBundlePath: installed.bundlePath
            )
        }

        // 3. Known alias table (checking installed apps first so real bundle IDs win).
        if let alias = Self.knownAliases[lower] {
            for candidateID in alias.bundleIDs {
                if let installed = byBundleID[candidateID.lowercased()] {
                    return ResolvedAppIdentity(
                        displayName: installed.displayName,
                        bundleID: installed.bundleID,
                        appBundlePath: installed.bundlePath
                    )
                }
            }
            if let installed = matchInstalledByName(alias.displayName) {
                return ResolvedAppIdentity(
                    displayName: installed.displayName,
                    bundleID: installed.bundleID,
                    appBundlePath: installed.bundlePath
                )
            }
            return ResolvedAppIdentity(
                displayName: alias.displayName,
                bundleID: alias.bundleIDs.first
            )
        }

        // 4. Compact / stripped-channel installed-app match (e.g. `t3code-v2` -> `T3 Code.app`).
        if let installed = matchInstalledByName(folderName) {
            return ResolvedAppIdentity(
                displayName: installed.displayName,
                bundleID: installed.bundleID,
                appBundlePath: installed.bundlePath
            )
        }

        return ResolvedAppIdentity(displayName: folderName, bundleID: nil)
    }

    /// Bundle IDs and app name the alias table lists for `folderName`, whether or not the app is installed.
    static func alias(forFolderName folderName: String) -> (bundleIDs: [String], displayName: String)? {
        knownAliases[folderName.lowercased()].map { ($0.bundleIDs, $0.displayName) }
    }

    /// `true` when `folderName` is a bundle ID or exactly the name of a known app. `resolve` also guesses from the
    /// start of a name, which is good enough for a title but not for deciding what may be deleted.
    func recognizes(folderName: String) -> Bool {
        let name = folderName.lowercased()
        if byBundleID[name] != nil || OtherUserCachesProbe.looksLikeBundleIdentifier(folderName) { return true }
        if byExactName[name] != nil || byCompactName[Self.compactKey(folderName)] != nil { return true }
        guard let alias = Self.knownAliases[name] else { return false }
        // Aliases without a bundle ID are too specific to mean anything else.
        return alias.bundleIDs.isEmpty || alias.bundleIDs.contains(where: isInstalled)
    }

    /// `true` when an app with exactly this bundle ID is in one of the Applications folders.
    func isInstalled(bundleID: String) -> Bool {
        byBundleID[bundleID.lowercased()] != nil
    }

    /// Strips non-alphanumeric separators for fuzzy folder-to-app matching (e.g. `"T3 Code"` -> `"t3code"`).
    public static func compactKey(_ value: String) -> String {
        value
            .lowercased()
            .unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }

    /// Removes common channel/version suffixes from Application Support folder or running app names
    /// (e.g. `t3code-v2` -> `t3code`, `T3 Code (Alpha)` -> `T3 Code`, `myapp-dev` -> `myapp`).
    public static func stripChannelSuffix(_ folderName: String) -> String {
        let lower = folderName.lowercased()
        let suffixes = [
            " (alpha)", " (beta)", " (dev)", " (canary)", " (nightly)", " (insiders)",
            "-v2", "-v3", "-v4", "-dev", "-beta", "-canary", "-alpha", "-nightly", "-insiders",
            " dev", " beta", " canary", " alpha", " nightly", " insiders"
        ]
        for suffix in suffixes where lower.hasSuffix(suffix) && folderName.count > suffix.count + 1 {
            return String(folderName.dropLast(suffix.count))
        }
        return folderName
    }

    private func matchInstalledByName(_ name: String) -> InstalledRecord? {
        let lower = name.lowercased()
        if let exact = byExactName[lower] {
            return exact
        }

        let compact = Self.compactKey(name)
        if !compact.isEmpty, let direct = byCompactName[compact] {
            return direct
        }

        let stripped = Self.stripChannelSuffix(name)
        if stripped != name {
            let strippedLower = stripped.lowercased()
            if let exact = byExactName[strippedLower] {
                return exact
            }
            let strippedCompact = Self.compactKey(stripped)
            if !strippedCompact.isEmpty {
                if let match = byCompactName[strippedCompact] {
                    return match
                }
                // Match installed apps whose compact name starts with the stripped stem (e.g. "t3code" -> "t3codealpha").
                if strippedCompact.count >= 4,
                   let prefixMatch = allRecords.first(where: { record in
                       record.compactKeys.contains { $0.hasPrefix(strippedCompact) }
                   }) {
                    return prefixMatch
                }
            }
        }

        return nil
    }

    private static func capitalizedFriendlyName(for bundleID: String) -> String {
        let raw = OtherUserCachesProbe.friendlyName(for: bundleID)
        guard !raw.isEmpty else { return bundleID }
        // Preserve already-cased names (like "VSCode ShipIt"), capitalize single all-lowercase words ("helium" -> "Helium").
        if raw == raw.lowercased() {
            return raw.prefix(1).uppercased() + raw.dropFirst()
        }
        return raw
    }
}
