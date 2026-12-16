import AppKit
import SweepitCore
import SwiftUI

/// Resolves real macOS app and system icons for scan items and per-app cache children.
@MainActor
enum ScanIconProvider {
    private static var hintCache: [ScanIconHint: NSImage] = [:]
    private static var bundleIconCache: [String: NSImage] = [:]
    private static var bundleNameCache: [String: String] = [:]

    static func image(for hint: ScanIconHint) -> NSImage? {
        if let existing = hintCache[hint] {
            return existing
        }
        let resolved = lookupImage(for: hint)
        if let resolved {
            hintCache[hint] = resolved
        }
        return resolved
    }

    /// Resolves an installed app's icon for a bundle-ID cache folder, falling back to the path's icon.
    static func image(for child: ScanChildItem) -> NSImage {
        if let bundleID = child.bundleIdentifierHint {
            if let cached = bundleIconCache[bundleID] {
                return cached
            }
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let icon = NSWorkspace.shared.icon(forFile: appURL.path)
                bundleIconCache[bundleID] = icon
                return icon
            }
        }
        return NSWorkspace.shared.icon(forFile: child.path)
    }

    /// Resolves the friendly macOS app name when a cache folder's bundle ID matches an installed app.
    static func displayTitle(for child: ScanChildItem) -> String {
        guard let bundleID = child.bundleIdentifierHint else {
            return child.title
        }
        if let cached = bundleNameCache[bundleID] {
            return cached
        }
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let name = FileManager.default.displayName(atPath: appURL.path)
                .replacingOccurrences(of: ".app", with: "")
            if !name.isEmpty {
                bundleNameCache[bundleID] = name
                return name
            }
        }
        bundleNameCache[bundleID] = child.title
        return child.title
    }

    private static func lookupImage(for hint: ScanIconHint) -> NSImage? {
        let fm = FileManager.default
        let candidates: [String] = switch hint {
        case .xcode:
            ["/Applications/Xcode.app", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/DeveloperFolderIcon.icns"]
        case .terminal:
            ["/System/Applications/Utilities/Terminal.app"]
        case .chrome:
            ["/Applications/Google Chrome.app"]
        case .spotify:
            ["/Applications/Spotify.app"]
        case .discord:
            ["/Applications/Discord.app"]
        case .trash:
            ["/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/FullTrashIcon.icns"]
        case .console:
            ["/System/Applications/Utilities/Console.app"]
        case .installer:
            ["/System/Library/CoreServices/Installer.app"]
        case .backup:
            ["/System/Library/CoreServices/Finder.app"]
        case .timeMachine:
            ["/System/Applications/Time Machine.app"]
        case .cache, .folder:
            ["/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericFolderIcon.icns"]
        }

        for path in candidates where fm.fileExists(atPath: path) {
            if path.hasSuffix(".icns"), let img = NSImage(contentsOfFile: path) {
                return img
            }
            return NSWorkspace.shared.icon(forFile: path)
        }
        return nil
    }
}

struct ScanItemIconView: View {
    let hint: ScanIconHint
    var size: CGFloat = 22

    var body: some View {
        if let nsImage = ScanIconProvider.image(for: hint) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "folder.fill")
                .font(.system(size: size * 0.72))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}
