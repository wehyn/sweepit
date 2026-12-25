import Darwin
import Foundation

/// Safety and classification rules for `~/.cache` shared by `HomeDotCacheProbe` and validation tests.
///
/// `~/.cache` itself is protected and never deleted. Only direct, non-hidden, non-symlink
/// top-level subdirectories inside `~/.cache` are classified into Safe (regenerating tool/package
/// caches) vs Review (downloaded models, runtimes, and unrecognized caches that move to Trash).
public enum HomeCacheRules {
    public enum Tier: Equatable, Hashable, Sendable {
        case safe
        case review
    }

    /// Top-level `~/.cache` directories known to be regenerating package/tool caches. Not `deno`, which also
    /// keeps the `localStorage` and local databases of scripts there.
    public static let safeDirectoryNames: Set<String> = [
        "uv",
        "pip",
        "pip-tools",
        "pre-commit",
        "ruff",
        "mypy",
        "go-build",
        "typescript",
        "yarn",
        "pnpm",
        "npm",
        "bun",
        "gh",
        "yt-dlp",
        "prisma",
        "vite-plus",
        "biome",
        "esbuild",
        "turbo",
        "nx",
        "chrome-devtools-mcp"
    ]

    /// Lowercased names of folders that hold large downloads (browsers, models, runtimes) or, for Poetry, whole
    /// virtual environments. Tools use either `~/.cache` or `~/Library/Caches`, so both are Review by this list.
    public static let largeDownloadNames: Set<String> = [
        "ms-playwright",
        "ms-playwright-go",
        "ms-playwright-mcp",
        "cypress",
        "puppeteer",
        "selenium",
        "electron",
        "electron-builder",
        "huggingface",
        "torch",
        "whisper",
        "llama.cpp",
        "lm-studio",
        "pypoetry"
    ]

    public static func isLargeDownload(_ entryName: String) -> Bool {
        largeDownloadNames.contains(entryName.lowercased())
    }

    /// Normalized path to `~/.cache` in `environment`.
    public static func rootPath(in environment: ProbeEnvironment) -> String {
        PathValidator.normalize(environment.homePath(".cache"))
    }

    /// Classifies a top-level entry name inside `~/.cache`.
    /// Returns `nil` for empty, hidden (`.DS_Store`, etc.), or multi-segment names.
    public static func classify(entryName: String) -> Tier? {
        guard !entryName.isEmpty,
              !entryName.hasPrefix("."),
              !entryName.contains("/"),
              entryName != ".."
        else { return nil }

        return safeDirectoryNames.contains(entryName) && !isLargeDownload(entryName) ? .safe : .review
    }

    /// Validates that `path` is a real, non-hidden, non-symlink top-level directory inside `~/.cache`
    /// (never `~/.cache` itself and never nested deeper) and returns its classification tier.
    public static func classify(path: String, environment: ProbeEnvironment) -> Tier? {
        guard !path.isEmpty,
              path.hasPrefix("/"),
              !path.contains("\0"),
              !path.contains("\n"),
              !path.contains("\r")
        else { return nil }

        let rawSegments = path.split(separator: "/", omittingEmptySubsequences: true)
        if rawSegments.contains("..") || rawSegments.contains(".") {
            return nil
        }

        let normalized = PathValidator.normalize(path)
        guard normalized == path else { return nil }

        let home = PathValidator.normalize(environment.homeDirectory)
        let root = rootPath(in: environment)
        guard normalized.hasPrefix(root + "/") else { return nil }

        let remainder = normalized.dropFirst(root.count + 1)
        let components = remainder.split(separator: "/").map(String.init)
        guard components.count == 1, let entryName = components.first else {
            return nil
        }

        guard let tier = classify(entryName: entryName) else {
            return nil
        }

        // Verify ~/.cache and the child entry are real directories (no symlinks) on the same device.
        guard let rootDevice = AppSupportCacheRules.verifyRealDirectoryChain(root, below: home),
              let childDevice = AppSupportCacheRules.verifyRealDirectoryChain(
                  normalized,
                  below: root,
                  expectedDevice: rootDevice
              ),
              childDevice == rootDevice
        else { return nil }

        return tier
    }
}
