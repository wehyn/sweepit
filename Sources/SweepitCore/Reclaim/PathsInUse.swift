import Darwin
import Foundation

/// Detects command-line tools and helpers running from inside a folder. These never show up in
/// `NSWorkspace.runningApplications`: an MCP server started by `npx` or `uvx`, for example.
public enum PathsInUse {
    /// Stands in for a bundle ID in "Skipped because … is currently running".
    public static let processLabel = "a process using this folder"

    /// Executable paths and full command lines that mention the home or per-user temporary folders,
    /// the only places Sweepit cleans that a process could be running from.
    public static func liveCommandLines() -> [String] {
        let home = NSHomeDirectory()
        return (executablePaths() + psCommandLines())
            .filter { $0.contains(home) || $0.contains("/var/folders/") }
            .map(withoutPrivateVar)
    }

    /// Paths of every running executable, wherever it lives. Unlike command lines, these never
    /// include a path that a process was only given as an argument.
    public static func liveExecutablePaths() -> [String] {
        executablePaths().map(withoutPrivateVar)
    }

    /// The first of `executablePaths` (from `liveExecutablePaths()`) that is inside the bundle.
    public static func executable(inside bundlePath: String, executablePaths: [String]) -> String? {
        let prefix = withoutPrivateVar(bundlePath) + "/"
        return executablePaths.first { $0.hasPrefix(prefix) }
    }

    private static func withoutPrivateVar(_ path: String) -> String {
        path.replacingOccurrences(of: "/private/var/", with: "/var/")
    }

    /// `true` when any command line mentions `path` itself or something inside it.
    public static func contains(_ path: String, commandLines: [String]) -> Bool {
        let target = guardedPath(for: path)
        return commandLines.contains { line in
            var searchStart = line.startIndex
            while let match = line.range(of: target, range: searchStart..<line.endIndex) {
                if match.upperBound == line.endIndex || "/ :\"'".contains(line[match.upperBound]) { return true }
                searchStart = match.upperBound
            }
            return false
        }
    }

    /// Google Updater runs beside its download cache, not from inside it.
    private static func guardedPath(for path: String) -> String {
        path.hasSuffix("/\(KnownCleanupRules.googleUpdaterRelativePath)/crx_cache")
            ? (path as NSString).deletingLastPathComponent
            : path
    }

    private static func executablePaths() -> [String] {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: max(64, capacity))
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(count).compactMap { pid in
            guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
            return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        }
    }

    private static func psCommandLines() -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axww", "-o", "command="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }
}
