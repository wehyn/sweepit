import Darwin

/// Low-level helpers shared by `DirectoryWalker` and `DiskMapScanner`.
enum POSIXWalk {
    /// Device + inode pair identifying a file regardless of how many hard links point at it.
    struct FileIdentity: Hashable, Sendable {
        let device: UInt64
        let inode: UInt64

        init(_ st: stat) {
            device = UInt64(bitPattern: Int64(st.st_dev))
            inode = st.st_ino
        }
    }

    /// Allocated on-disk size (`st_blocks` is in 512-byte units on Darwin).
    /// Never falls back to `st_size`: sparse files and iCloud placeholders really do use 0 blocks.
    static func allocatedBytes(from st: stat) -> Int64 {
        max(0, Int64(st.st_blocks) * 512)
    }

    /// Whether an entry lives on a different volume (mounted disk image, network share) than the walk's root.
    static func isOnOtherVolume(_ st: stat, rootDevice: dev_t) -> Bool {
        st.st_dev != rootDevice
    }

    /// `lstat` that never follows symlinks. Returns the `errno` on failure.
    static func lstatEntry(_ path: String) -> Result<stat, POSIXFailure> {
        var st = stat()
        guard lstat(path, &st) == 0 else { return .failure(POSIXFailure(code: errno)) }
        return .success(st)
    }

    /// Why the folder `path` can't be listed, or `nil` when it can.
    static func openFailure(_ path: String) -> POSIXFailure? {
        guard let dir = opendir(path) else { return POSIXFailure(code: errno) }
        closedir(dir)
        return nil
    }

    /// Whether an entry with this `d_type` can be a folder. Some file systems don't fill the type in, so an
    /// unknown one still has to be looked up. A symlink to a folder is not a folder.
    static func mayBeDirectory(_ type: UInt8) -> Bool {
        type == UInt8(DT_DIR) || type == UInt8(DT_UNKNOWN)
    }

    /// Calls `body` with every entry name of `dirPath` except `.` and `..`.
    /// `directoriesOnly` leaves out entries the listing itself shows are not folders. Callers must still check
    /// the rest with `lstatEntry`.
    /// Returns `nil` on success or the `opendir` failure.
    @discardableResult
    static func forEachEntry(
        in dirPath: String,
        directoriesOnly: Bool = false,
        _ body: (String) throws -> Void
    ) rethrows -> POSIXFailure? {
        guard let dir = opendir(dirPath) else { return POSIXFailure(code: errno) }
        defer { closedir(dir) }
        while let entry = readdir(dir) {
            if directoriesOnly && !mayBeDirectory(entry.pointee.d_type) { continue }
            let name = withUnsafePointer(to: entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN)) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            try body(name)
        }
        return nil
    }

    /// An entry from `forEachStat`. Only valid inside its closure, because the name is not copied.
    struct StatEntry {
        let parent: String
        let nameBytes: UnsafePointer<CChar>
        /// What `lstatEntry` returns for `path`.
        let status: Result<stat, POSIXFailure>

        var name: String { String(cString: nameBytes) }
        var path: String { childPath(parent, name) }
    }

    /// `forEachEntry` plus `lstatEntry` in one step, for walks over many files. The kernel looks each entry up in
    /// the open folder instead of resolving its full path again, and names and paths are only built when read.
    /// `directoriesOnly` works as in `forEachEntry` and saves the lookup of every entry it leaves out.
    @discardableResult
    static func forEachStat(
        in dirPath: String,
        directoriesOnly: Bool = false,
        _ body: (StatEntry) throws -> Void
    ) rethrows -> POSIXFailure? {
        guard let dir = opendir(dirPath) else { return POSIXFailure(code: errno) }
        defer { closedir(dir) }
        let descriptor = dirfd(dir)
        let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name)!
        while let entry = readdir(dir) {
            if directoriesOnly && !mayBeDirectory(entry.pointee.d_type) { continue }
            let name = UnsafeRawPointer(entry).advanced(by: nameOffset).assumingMemoryBound(to: CChar.self)
            if strcmp(name, ".") == 0 || strcmp(name, "..") == 0 { continue }
            var st = stat()
            let status: Result<stat, POSIXFailure> = fstatat(descriptor, name, &st, AT_SYMLINK_NOFOLLOW) == 0
                ? .success(st)
                : .failure(POSIXFailure(code: errno))
            try body(StatEntry(parent: dirPath, nameBytes: name, status: status))
        }
        return nil
    }

    static func childPath(_ parent: String, _ name: String) -> String {
        parent == "/" ? "/\(name)" : "\(parent)/\(name)"
    }
}

struct POSIXFailure: Error {
    let code: Int32

    var isPermissionDenied: Bool { code == EACCES || code == EPERM }
}
