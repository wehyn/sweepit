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
