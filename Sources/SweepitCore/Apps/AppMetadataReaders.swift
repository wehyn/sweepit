import CoreServices
import Darwin
import Foundation
import Security

/// Live readers for app metadata that only macOS services can provide. Tests inject fakes instead.
public enum AppMetadataReaders {
    /// Spotlight's `kMDItemLastUsedDate` for a bundle, or nil when Spotlight has no record.
    public static func spotlightLastUsedDate(bundlePath: String) -> Date? {
        guard let item = MDItemCreate(kCFAllocatorDefault, bundlePath as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// Team ID and application groups from the bundle's code signature. Reads the signature only;
    /// it does not validate it, so it is used just to narrow group-container matching.
    public static func codeSigningInfo(bundlePath: String) -> AppSigningInfo? {
        var staticCode: SecStaticCode?
        let url = URL(fileURLWithPath: bundlePath) as CFURL
        guard SecStaticCodeCreateWithPath(url, [], &staticCode) == errSecSuccess, let staticCode else {
            return nil
        }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &info) == errSecSuccess,
              let dict = info as? [String: Any]
        else { return nil }

        let teamID = (dict[kSecCodeInfoTeamIdentifier as String] as? String)
            .flatMap { AppOwnedLocation.isValidTeamID($0) ? $0 : nil }
        let entitlements = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        let groups = entitlements?["com.apple.security.application-groups"] as? [String] ?? []
        return AppSigningInfo(teamID: teamID, applicationGroups: groups)
    }

    /// True when `path` lives on a read-only volume, such as the sealed system volume.
    /// (`st_dev` can't tell: firmlinks make /Applications report the data volume's device.)
    public static func isOnReadOnlyVolume(_ path: String) -> Bool {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return true }
        return (info.f_flags & UInt32(MNT_RDONLY)) != 0
    }

    /// Sweepit's own bundle path when running from a `.app`, so it is never offered for removal.
    public static func currentAppBundlePath() -> String? {
        let path = Bundle.main.bundlePath
        return path.lowercased().hasSuffix(".app") ? PathValidator.normalize(path) : nil
    }
}
