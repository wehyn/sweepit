import Foundation

/// Which entries of `~/Library/Caches` the general cache row may offer.
public enum UserCacheRules {
    /// Vendor folders shared by several apps: listed one level down, never removed whole.
    static let sharedVendorFolders: Set<String> = ["Google"]

    /// Google browsers whose cache folder name is not a bundle ID.
    private static let vendorBundleIDs: [String: String] = [
        "Google/Chrome": "com.google.Chrome",
        "Google/Chrome Beta": "com.google.Chrome.beta",
        "Google/Chrome Dev": "com.google.Chrome.dev",
        "Google/Chrome Canary": "com.google.Chrome.canary"
    ]

    /// Vendor folders that hold caches of several apps, by lowercased name, and the bundle ID prefix of those
    /// apps. Any of them running protects the folder.
    private static let vendorBundleIDPrefixes: [String: String] = [
        "google": "com.google",
        "microsoft": "com.microsoft",
        "mozilla": "org.mozilla",
        "bravesoftware": "com.brave",
        "adobe": "com.adobe"
    ]

    /// Caches of macOS services whose folder name is not a `com.apple.` ID.
    private static let systemServiceFolders: Set<String> = ["geoservices", "familycircle", "familycircled", "gamekit"]

    /// `true` for caches of macOS itself. Its services never count as running apps, so nothing could tell that
    /// one is using its cache. Caches of Apple apps (`isInstalledApp`) are fine: those do show up when running.
    static func belongsToSystem(_ folderName: String, isInstalledApp: (String) -> Bool) -> Bool {
        let name = folderName.lowercased()
        if systemServiceFolders.contains(name) { return true }
        return name.hasPrefix("com.apple.") && !isInstalledApp(name)
    }

    /// Lowercased bundle IDs of the apps that come with macOS (Music, Photos…).
    static func systemAppBundleIDs(environment: ProbeEnvironment) -> Set<String> {
        let scanner = AppInventoryScanner(environment: environment)
        return Set(["System/Applications", "System/Applications/Utilities"]
            .flatMap { scanner.bundleIDs(inFolder: environment.systemPath($0)) }
            .map { $0.lowercased() })
    }

    /// Bundle IDs (or prefixes of them) and app names that may own the cache at `path`, judged by its folder
    /// name alone. `nil` outside `~/Library/Caches`.
    static func possibleOwners(ofCacheAt path: String) -> (bundleIDs: [String], names: [String])? {
        guard let marker = path.range(of: "/Library/Caches/") else { return nil }
        let parts = path[marker.upperBound...].split(separator: "/").map(String.init)
        guard let first = parts.first, let folder = parts.last else { return nil }
        if let known = vendorBundleIDs[parts.joined(separator: "/")] { return ([known], [folder]) }

        let alias = AppSupportAppResolver.alias(forFolderName: folder)
        var bundleIDs = alias?.bundleIDs ?? []
        if folder.contains(".") { bundleIDs.append(folder) }
        if let prefix = vendorBundleIDPrefixes[first.lowercased()] { bundleIDs.append(prefix) }
        return (bundleIDs, [folder] + (alias.map { [$0.displayName] } ?? []))
    }

    /// Lowercased names of tools that keep a plain cache in `~/Library/Caches`, besides those that also use
    /// `~/.cache` (`HomeCacheRules.safeDirectoryNames`).
    private static let toolCacheNames: Set<String> = [
        "cocoapods", "composer", "goimports", "golangci-lint", "gopls", "node-gyp"
    ]

    /// Suffixes of the download folders that app updaters keep beside an app's own cache.
    private static let updaterSuffixes = [".ShipIt", "-updater"]

    /// `true` when the folder's name says which app or tool it belongs to and that it is a cache. Anything else
    /// may be the only copy of something, so it is never deleted for good by default.
    static func isRecognized(_ relative: String, resolver: AppSupportAppResolver) -> Bool {
        let parts = relative.split(separator: "/").map(String.init)
        guard let first = parts.first, let folder = parts.last else { return false }
        if vendorBundleIDPrefixes[first.lowercased()] != nil { return true }
        let name = folder.lowercased()
        if toolCacheNames.contains(name) || HomeCacheRules.safeDirectoryNames.contains(name) { return true }
        let owners = [folder] + updaterSuffixes.filter(folder.hasSuffix).map { String(folder.dropLast($0.count)) }
        return owners.contains {
            resolver.resolve(folderName: $0).bundleID != nil || AppSupportAppResolver.alias(forFolderName: $0) != nil
        }
    }

    static func bundleID(forRelativePath relative: String) -> String? {
        vendorBundleIDs[relative]
    }

    /// `true` for paths under `~/Library/Caches` that must never be removed: IntelliJ-based IDEs keep
    /// Local History (undo history for source code) there, and shared vendor folders mix several apps.
    public static func isRefused(_ path: String, environment: ProbeEnvironment) -> Bool {
        let root = PathValidator.normalize(environment.homePath("Library/Caches"))
        guard path.hasPrefix(root + "/") else { return false }
        let parts = path.dropFirst(root.count + 1).split(separator: "/").map { $0.lowercased() }
        guard let first = parts.first else { return false }
        if first == "jetbrains" { return true }
        if first == "google", parts.count > 1, parts[1].hasPrefix("androidstudio") { return true }
        return parts.count == 1 && sharedVendorFolders.contains { $0.lowercased() == first }
    }
}
