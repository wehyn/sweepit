import AppKit
import SweepitCore
import SwiftUI

/// Resolves real macOS app and system icons for scan items and per-app cache children.
@MainActor
enum ScanIconProvider {
    private static var hintCache: [ScanIconHint: NSImage] = [:]
    private static var bundleIconCache: [String: NSImage] = [:]
    /// Bundle IDs without an installed app, so rows don't look them up on every redraw.
    private static var missingBundleIDs: Set<String> = []
    private static var bundleNameCache: [String: String] = [:]
    private static var processIconCache: [String: NSImage] = [:]
    private static var fileIconCache: [String: NSImage] = [:]

    /// Resolves and caches a real macOS Finder icon for any filesystem path (folders, apps, files).
    static func fileIcon(forPath path: String) -> NSImage {
        let key = DiskTreeNode.standardizedPath(path)
        if let cached = fileIconCache[key] {
            return cached
        }
        let icon = NSWorkspace.shared.icon(forFile: key)
        if fileIconCache.count > 256 {
            fileIconCache.removeAll(keepingCapacity: true)
        }
        fileIconCache[key] = icon
        return icon
    }

    /// Resolves a real macOS app or executable icon for a running process path, cached for live polling.
    static func processIcon(executablePath: String?) -> NSImage? {
        guard let path = executablePath, !path.isEmpty else { return nil }
        let iconTarget = enclosingAppBundlePath(for: path) ?? path
        if let cached = processIconCache[iconTarget] {
            return cached
        }
        guard FileManager.default.fileExists(atPath: iconTarget) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: iconTarget)
        if processIconCache.count > 256 {
            processIconCache.removeAll(keepingCapacity: true)
        }
        processIconCache[iconTarget] = icon
        return icon
    }

    private static func enclosingAppBundlePath(for executablePath: String) -> String? {
        // Match outer `.app` bundle (skipping nested helper `.app`s only if outer exists;
        // actually the first `.app/` segment corresponds to the parent user-facing app bundle).
        guard let range = executablePath.range(of: ".app/") else {
            return executablePath.hasSuffix(".app") ? executablePath : nil
        }
        return String(executablePath[..<range.upperBound].dropLast())
    }

    static func image(for hint: ScanIconHint, bundleIdentifierHint: String? = nil) -> NSImage? {
        if let bundleID = bundleIdentifierHint, let icon = appIcon(bundleID: bundleID) { return icon }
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
        if let bundleID = child.bundleIdentifierHint, let icon = appIcon(bundleID: bundleID) { return icon }
        return fileIcon(forPath: child.path)
    }

    private static func appIcon(bundleID: String) -> NSImage? {
        if let cached = bundleIconCache[bundleID] { return cached }
        guard !missingBundleIDs.contains(bundleID) else { return nil }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            missingBundleIDs.insert(bundleID)
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        bundleIconCache[bundleID] = icon
        return icon
    }

    /// Resolves the friendly macOS app name when a cache folder's own name IS a bundle identifier
    /// (e.g. `~/Library/Caches/com.microsoft.VSCode.ShipIt`). Preserves concise relative titles for
    /// Application Support cache children (e.g. `Code Cache`, `Partitions/t3code-preview-…/Code Cache`).
    static func displayTitle(for child: ScanChildItem) -> String {
        guard let bundleID = child.bundleIdentifierHint,
              (child.path as NSString).lastPathComponent == bundleID
        else {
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

    /// Optional secondary line for a child row: shown for bundle-ID cache folders when it adds context
    /// beyond the resolved display title, and omitted for Application Support relative-path rows.
    static func subtitle(for child: ScanChildItem) -> String? {
        guard let bundleID = child.bundleIdentifierHint,
              (child.path as NSString).lastPathComponent == bundleID
        else {
            return nil
        }
        let title = displayTitle(for: child)
        return bundleID == title ? nil : bundleID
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
    var bundleIdentifierHint: String? = nil
    var size: CGFloat = 22

    var body: some View {
        if let nsImage = ScanIconProvider.image(for: hint, bundleIdentifierHint: bundleIdentifierHint) {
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
